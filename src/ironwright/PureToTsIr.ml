(** Analysis: from the Pure AST of a Stateright model to the TS-IR.

    Reads the methods of the crate's [stateright::Model] impl as they are after
    all the micro-passes (the input of the Lean extraction), and builds a
    {!TsIr} description of the model. Each method comes with the functions the
    micro-passes generated for its loops ({!TranslateCore.fun_and_loops}): one
    per loop ([f^loopN], a call to the loop fixed-point operator) and one per
    loop body ([f^loopN^body]).

    Phase 1 of {!PureToVeil}: runs during the extraction, on the translated
    functions of the extraction context. *)

open Pure
open PureUtils
open TranslateCore
open TsIr

let log = Logging.ironwright_log

(** Give up on the model. Unlike [%craise], this does not register an Aeneas
    error: a model the analysis does not support only means no Veil module, and
    must not affect the Lean output. The caller catches [CFailure]. Use with
    [%add_loc]. *)
let unsupported (file : string) (line : int) (span : Meta.span option)
    (msg : string) : 'a =
  Errors.craise_opt_span_silent file line span msg

(** The context of the analysis: the crate's declarations, which do not change
    during the analysis, and a supply of fresh variables. *)
type ctx = {
  trans_ctx : trans_ctx;
  type_decls : type_decl TypeDeclId.Map.t;
  trait_decls : trait_decl TraitDeclId.Map.t;
  trait_impls : trait_impl TraitImplId.Map.t;
  trans_funs : pure_fun_translation FunDeclId.Map.t;
      (** The functions after all the micro-passes. *)
  fresh_fvar_id : unit -> fvar_id;
}

(** The parts of the crate's [stateright::Model] impl the analysis reads. The
    bodies of the methods, and of their loop and loop body functions, are open:
    their variables are free variables from [ctx.fresh_fvar_id]. *)
type model_impl = {
  impl : trait_impl;
  model_ty : ty;  (** The type implementing [Model] ([self]). *)
  state_ty : ty;  (** [Model::State]. *)
  action_ty : ty;  (** [Model::Action]. *)
  init_states : pure_fun_translation;
  actions : pure_fun_translation;
  next_state : pure_fun_translation;
}

let is_model_impl (ctx : ctx) (impl : trait_impl) : bool =
  match
    TraitDeclId.Map.find_opt impl.impl_trait.trait_decl_id
      ctx.trans_ctx.crate.trait_decls
  with
  | None -> false
  | Some decl ->
      name_to_string ctx.trans_ctx decl.item_meta.name = "stateright::Model"

(** Whether Aeneas failed to translate (part of) a function: it then has no
    body, or [EError] nodes in its body. *)
let has_error (f : fun_decl) : bool =
  match f.body with
  | None -> true
  | Some body ->
      let found = ref false in
      let visitor =
        object
          inherit [_] iter_expr
          method! visit_EError _ _ _ = found := true
        end
      in
      visitor#visit_texpr () body.body;
      !found

(** Open the body of a function: its bound variables become fresh free
    variables. *)
let open_fun_decl (ctx : ctx) (f : fun_decl) : fun_decl =
  {
    f with
    body =
      Option.map
        (fun b -> snd (open_all_fun_body ctx.fresh_fvar_id f.item_meta.span b))
        f.body;
  }

(** Find the crate's (only) impl of [stateright::Model], its types and its
    methods. *)
let find_model_impl (ctx : ctx) : model_impl =
  let impl =
    match
      List.filter (is_model_impl ctx) (TraitImplId.Map.values ctx.trait_impls)
    with
    | [ impl ] -> impl
    | [] ->
        [%add_loc] unsupported None
          "The crate has no implementation of stateright::Model"
    | _ ->
        [%add_loc] unsupported None
          "The crate has several implementations of stateright::Model"
  in
  let span = Some impl.item_meta.span in
  let model_trait_id = impl.impl_trait.trait_decl_id in
  let decl =
    match TraitDeclId.Map.find_opt model_trait_id ctx.trait_decls with
    | Some decl -> decl
    | None ->
        [%add_loc] unsupported span
          "Aeneas could not translate the trait stateright::Model"
  in
  (* The type the impl gives to the trait's type parameter [name]: [Self] (the
     model type), [Self_State] or [Self_Action]. *)
  let type_arg (name : string) : ty =
    let arg =
      Option.bind
        (List.find_index
           (fun (p : type_param) -> p.name = name)
           decl.generics.types)
        (List.nth_opt impl.impl_trait.decl_generics.types)
    in
    match arg with
    | Some ty -> ty
    | None ->
        [%add_loc] unsupported span
          ("The impl of stateright::Model has no type for " ^ name)
  in
  (* The method after all the micro-passes, with its loop functions, opened *)
  let method_decl (name : string) : pure_fun_translation =
    match List.find_opt (fun (_, n, _) -> n = name) impl.methods with
    | None ->
        [%add_loc] unsupported span
          ("The impl of stateright::Model has no method " ^ name)
    | Some (_, _, (fref : fun_decl_ref binder)) -> (
        match
          FunDeclId.Map.find_opt fref.binder_value.fun_id ctx.trans_funs
        with
        | Some trans
          when not
                 (has_error trans.f
                 || List.exists has_error trans.loops
                 || List.exists has_error trans.bodies) ->
            {
              f = open_fun_decl ctx trans.f;
              loops = List.map (open_fun_decl ctx) trans.loops;
              bodies = List.map (open_fun_decl ctx) trans.bodies;
            }
        | _ ->
            [%add_loc] unsupported span
              ("Aeneas could not translate the method " ^ name
             ^ " of stateright::Model"))
  in
  {
    impl;
    model_ty = type_arg "Self";
    state_ty = type_arg "Self_State";
    action_ty = type_arg "Self_Action";
    init_states = method_decl "init_states";
    actions = method_decl "actions";
    next_state = method_decl "next_state";
  }

let lookup_adt (ctx : ctx) (span : Meta.span) (what : string) (ty : ty) :
    type_decl * generic_args =
  match ty with
  | TAdt (TAdtId id, generics) -> (
      match TypeDeclId.Map.find_opt id ctx.type_decls with
      | Some decl -> (decl, generics)
      | None ->
          [%add_loc] unsupported (Some span)
            ("Aeneas could not translate the type of " ^ what))
  | _ ->
      [%add_loc] unsupported (Some span)
        (what ^ " must be a type defined in the crate")

let mk_field_var (ctx : ctx) (subst : subst) (i : int) (f : Pure.field) : fvar =
  let name =
    match f.field_name with
    | Some name -> name
    | None -> "x" ^ string_of_int i
  in
  let ty = ty_substitute subst f.field_ty in
  { id = ctx.fresh_fvar_id (); basename = Some name; ty }

(** The fields of a struct type, each with a fresh variable. *)
let flatten_struct (ctx : ctx) (span : Meta.span) (what : string) (ty : ty) :
    TsIr.field list =
  let decl, generics = lookup_adt ctx span what ty in
  match decl.kind with
  | Struct fields ->
      let subst = make_subst_from_generics decl.generics generics in
      List.mapi
        (fun i f ->
          { field_id = FieldId.of_int i; var = mk_field_var ctx subst i f })
        fields
  | Enum _ | Opaque ->
      [%add_loc] unsupported (Some span) (what ^ " must be a struct")

(** One action per variant of the action enum, with its payload. Guards and
    updates are not analyzed yet. *)
let action_skeletons (ctx : ctx) (span : Meta.span) (ty : ty) : action list =
  let decl, generics = lookup_adt ctx span "Model::Action" ty in
  match decl.kind with
  | Enum variants ->
      let subst = make_subst_from_generics decl.generics generics in
      List.mapi
        (fun i (v : variant) ->
          let params =
            List.mapi
              (fun j f -> { pvar = mk_field_var ctx subst j f })
              v.fields
          in
          {
            variant_id = VariantId.of_int i;
            name = v.variant_name;
            params;
            guard = And [] (* Not analyzed yet *);
            updates = [] (* Not analyzed yet *);
          })
        variants
  | Struct _ | Opaque ->
      [%add_loc] unsupported (Some span) "Model::Action must be an enum"

(** The Rust name of the type implementing [Model]: the last identifier of its
    path. *)
let model_name (ctx : ctx) (span : Meta.span) (ty : ty) : string =
  let decl, _ = lookup_adt ctx span "the type implementing Model" ty in
  let name = LlbcAstUtils.strip_target_suffix decl.item_meta.name in
  TypesUtils.as_ident (Collections.List.last name)

(** The TS-IR of the crate's Stateright model, from the translated functions
    [trans_funs] (after all the micro-passes), and the span of the impl of
    [Model] (for the error messages of the emission). Raises [CFailure] (without
    registering an Aeneas error) if the crate has no model, or if the model is
    not supported. *)
let translate_model (trans_ctx : trans_ctx)
    (type_decls : type_decl TypeDeclId.Map.t)
    (trait_decls : trait_decl TraitDeclId.Map.t)
    (trait_impls : trait_impl TraitImplId.Map.t)
    (trans_funs : pure_fun_translation FunDeclId.Map.t) : model * Meta.span =
  let _, fresh_fvar_id = FVarId.fresh_stateful_generator () in
  let ctx =
    {
      trans_ctx;
      type_decls;
      trait_decls;
      trait_impls;
      trans_funs;
      fresh_fvar_id;
    }
  in
  let m = find_model_impl ctx in
  let span = m.impl.item_meta.span in
  ( {
      name = model_name ctx span m.model_ty;
      consts = flatten_struct ctx span "the type implementing Model" m.model_ty;
      vars = flatten_struct ctx span "Model::State" m.state_ty;
      inits = [] (* Not analyzed yet *);
      actions = action_skeletons ctx span m.action_ty;
    },
    span )
