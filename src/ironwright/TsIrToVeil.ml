(** Emission: from the TS-IR to a Veil module (phase 2 of {!PureToVeil}).

    Prints a {!TsIr} model as a Veil module, a Lean file written next to
    Aeneas's Lean output:
    {[
      module
      public import Veil
      public import <the crate's Funs module>
      open ... <the crate's namespace>

      veil module <the type implementing Model>
      immutable individual <const> : <type>    -- the fields of self
      individual <var> : <type>                -- the fields of Model::State
      #gen_state
      after_init { ... }
      action <variant> (<payload>) { require <guard>; <field> := <value> }
      end <the type implementing Model>
    ]}

    Reuses the Lean extraction: names, types and Pure expressions are printed as
    {!Extract} prints them. *)

open Pure
open PureUtils
open ExtractBase
open TsIr
module F = Format

let log = Logging.ironwright_log

let print_ty (span : Meta.span) (ctx : extraction_ctx) (fmt : F.formatter)
    (ty : ty) : unit =
  ExtractTypes.extract_ty span ctx fmt TypeDeclId.TreeSet.empty ~inside:false ty

(** Print a Pure expression. The failure semantics of Rust (panics, overflows)
    in Veil are not decided yet: we only print the expressions which cannot
    fail. *)
let print_texpr (span : Meta.span) (ctx : extraction_ctx) (fmt : F.formatter)
    ~(inside : bool) (e : texpr) : unit =
  if is_result_ty e.ty then
    [%add_loc] PureToTsIr.unsupported (Some span)
      "Veil mode: an expression which can fail (the failure semantics are not \
       decided yet)";
  Extract.extract_texpr span ctx fmt ~inside ~inside_do:false e

(** A statement or declaration on its own line(s), with the continuation lines
    indented. *)
let print_line (fmt : F.formatter) (print : unit -> unit) : unit =
  F.pp_print_cut fmt ();
  F.pp_open_hovbox fmt 2;
  print ();
  F.pp_close_box fmt ()

(** [x := e] or [let x := e] *)
let print_assign (span : Meta.span) (ctx : extraction_ctx) (fmt : F.formatter)
    (lhs : string) (e : texpr) : unit =
  print_line fmt (fun () ->
      F.pp_print_string fmt (lhs ^ " :=");
      F.pp_print_space fmt ();
      print_texpr span ctx fmt ~inside:false e)

(** Explicit binders: [(x : T) (y : U)]. *)
let print_binders (span : Meta.span) (ctx : extraction_ctx) (fmt : F.formatter)
    (vars : (string * fvar) list) : unit =
  List.iter
    (fun (name, (v : fvar)) ->
      F.pp_print_space fmt ();
      F.pp_open_hovbox fmt 0;
      F.pp_print_string fmt ("(" ^ name ^ " :");
      F.pp_print_space fmt ();
      print_ty span ctx fmt v.ty;
      F.pp_print_string fmt ")";
      F.pp_close_box fmt ())
    vars

(** A block: [header {], the statements (indented), [}]. An empty block gets
    [pure ()], since Veil does not accept an empty one. *)
let print_block (fmt : F.formatter) (header : unit -> unit)
    (stmts : (unit -> unit) list) : unit =
  F.pp_print_cut fmt ();
  F.pp_print_cut fmt ();
  F.pp_open_vbox fmt 2;
  F.pp_open_hovbox fmt 4;
  header ();
  F.pp_print_string fmt " {";
  F.pp_close_box fmt ();
  (match stmts with
  | [] -> print_line fmt (fun () -> F.pp_print_string fmt "pure ()")
  | _ -> List.iter (fun stmt -> stmt ()) stmts);
  F.pp_close_box fmt ();
  F.pp_print_cut fmt ();
  F.pp_print_string fmt "}"

(** Reserve Veil's keywords, as the extraction reserves Lean's: the variables we
    register get other names. *)
let reserve_veil_keywords (ctx : extraction_ctx) : extraction_ctx =
  let strict_names_map =
    List.fold_left
      (fun nm name -> names_map_add_unchecked (KeywordId, None) name nm)
      ctx.names_maps.strict_names_map VeilKeywords.veil_keywords
  in
  { ctx with names_maps = { ctx.names_maps with strict_names_map } }

(** Register variables in the context: they get unique, escaped names, by which
    the extraction prints them. *)
let add_vars (span : Meta.span) (ctx : extraction_ctx) (vars : fvar list) :
    extraction_ctx * (string * fvar) list =
  let ctx, names = ctx_add_vars span vars ctx in
  (ctx, List.combine names vars)

let print_individuals (span : Meta.span) (ctx : extraction_ctx)
    (fmt : F.formatter) (kw : string) (fields : (string * fvar) list) : unit =
  List.iter
    (fun (name, (v : fvar)) ->
      print_line fmt (fun () ->
          F.pp_print_string fmt (kw ^ " " ^ name ^ " :");
          F.pp_print_space fmt ();
          print_ty span ctx fmt v.ty))
    fields

let rec print_guard (span : Meta.span) (ctx : extraction_ctx)
    (fmt : F.formatter) ~(inside : bool) (g : guard) : unit =
  let print_list (op : string) (gs : guard list) =
    if inside then F.pp_print_string fmt "(";
    List.iteri
      (fun i g ->
        if i > 0 then (
          F.pp_print_string fmt (" " ^ op);
          F.pp_print_space fmt ());
        print_guard span ctx fmt ~inside:true g)
      gs;
    if inside then F.pp_print_string fmt ")"
  in
  match g with
  | Atom e -> print_texpr span ctx fmt ~inside e
  | Not g ->
      if inside then F.pp_print_string fmt "(";
      F.pp_print_string fmt "¬ ";
      print_guard span ctx fmt ~inside:true g;
      if inside then F.pp_print_string fmt ")"
  | And [] -> F.pp_print_string fmt "True"
  | Or [] -> F.pp_print_string fmt "False"
  | And [ g ] | Or [ g ] -> print_guard span ctx fmt ~inside g
  | And gs -> print_list "∧" gs
  | Or gs -> print_list "∨" gs

(** The statements of an action: [require guard], then the updates. *)
let action_stmts (span : Meta.span) (ctx : extraction_ctx) (fmt : F.formatter)
    (a : action) : (unit -> unit) list =
  let require =
    match a.guard with
    | And [] -> []
    | g ->
        [
          (fun () ->
            print_line fmt (fun () ->
                F.pp_print_string fmt "require";
                F.pp_print_space fmt ();
                print_guard span ctx fmt ~inside:false g));
        ]
  in
  let field_name (u : update) = ctx_get_var span u.field ctx in
  (* The values are computed from the state before the action, but Veil's
     assignments are sequential: if a value reads a field that an earlier update
     assigns, we first compute all the values. *)
  let reads_assigned_field =
    let rec check assigned (us : update list) =
      match us with
      | [] -> false
      | u :: us ->
          (not (FVarId.Set.disjoint (texpr_get_fvars u.value) assigned))
          || check (FVarId.Set.add u.field assigned) us
    in
    check FVarId.Set.empty a.updates
  in
  let updates =
    if reads_assigned_field then
      let tmps =
        List.map
          (fun u -> basename_to_unique ctx (field_name u ^ "_next"))
          a.updates
      in
      List.map2
        (fun tmp (u : update) () ->
          print_assign span ctx fmt ("let " ^ tmp) u.value)
        tmps a.updates
      @ List.map2
          (fun tmp u () ->
            print_line fmt (fun () ->
                F.pp_print_string fmt (field_name u ^ " := " ^ tmp)))
          tmps a.updates
    else
      List.map
        (fun (u : update) () ->
          print_assign span ctx fmt (field_name u) u.value)
        a.updates
  in
  require @ updates

(** [action Variant (x : T) ... { ... }] *)
let print_action (span : Meta.span) (ctx : extraction_ctx) (fmt : F.formatter)
    (a : action) : unit =
  let ctx, params =
    add_vars span ctx (List.map (fun (p : param) -> p.pvar) a.params)
  in
  print_block fmt
    (fun () ->
      F.pp_print_string fmt ("action " ^ escape_name a.name);
      print_binders span ctx fmt params)
    (action_stmts span ctx fmt a)

(** Write the Veil module of [model] to [filename]. [imports] are the Lean
    modules of the crate the Veil module uses, and [namespace] the namespace of
    their definitions. [span] is the span of the impl of [Model], for the error
    messages. *)
let emit (ctx : extraction_ctx) ~(span : Meta.span) ~(filename : string)
    ~(imports : string list) ~(namespace : string) (model : model) : unit =
  let ctx = reserve_veil_keywords ctx in
  (* Register the fields: they get unique names, by which the expressions refer
     to them. *)
  let field_vars = List.map (fun (f : field) -> f.var) in
  let ctx, consts = add_vars span ctx (field_vars model.consts) in
  let ctx, vars = add_vars span ctx (field_vars model.vars) in
  let name = escape_name model.name in

  let out = open_out filename in
  let fmt = F.formatter_of_out_channel out in
  FormatCompat.use_byte_width fmt;
  F.pp_set_margin fmt 80;
  F.pp_open_vbox fmt 0;
  let line (s : string) =
    F.pp_print_string fmt s;
    F.pp_print_cut fmt ()
  in
  (* Header and imports *)
  line "-- THIS FILE WAS AUTOMATICALLY GENERATED BY AENEAS (Veil mode)";
  line ("-- [" ^ model.name ^ "]: the implementation of stateright::Model");
  line "module";
  line "";
  line "public import Veil";
  List.iter (fun m -> line ("public import " ^ m)) imports;
  line "";
  line ("open Aeneas Aeneas.Std Result ControlFlow Error " ^ namespace);
  (* As in Aeneas's Lean files (the payload of an action is unused until we
     analyze its updates) *)
  line "set_option linter.unusedVariables false";
  line "";
  F.pp_print_string fmt ("veil module " ^ name);
  F.pp_print_cut fmt ();
  (* State *)
  print_individuals span ctx fmt "immutable individual" consts;
  if consts <> [] then F.pp_print_cut fmt ();
  print_individuals span ctx fmt "individual" vars;
  F.pp_print_cut fmt ();
  print_line fmt (fun () -> F.pp_print_string fmt "#gen_state");
  (* Initial state: not translated yet *)
  print_block fmt (fun () -> F.pp_print_string fmt "after_init") [];
  (* Actions: they call Aeneas's Lean functions directly *)
  List.iter (print_action span ctx fmt) model.actions;
  F.pp_print_cut fmt ();
  F.pp_print_cut fmt ();
  F.pp_print_string fmt ("end " ^ name);
  F.pp_close_box fmt ();
  F.pp_print_newline fmt ();
  close_out out;
  log#linfo (lazy ("Generated: " ^ filename))
