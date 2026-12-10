(** Printing the TS-IR, for debugging. Types and expressions are printed by
    {!PrintPure}; variables are printed as [name^id]. *)

open Pure
open TsIr

type fmt_env = PrintPure.fmt_env

(** Register the model's variables, so that expressions print their names. *)
let add_vars (env : fmt_env) (vars : fvar list) : fmt_env =
  let add fvars (v : fvar) =
    match v.basename with
    | Some name -> FVarId.Map.add v.id name fvars
    | None -> fvars
  in
  { env with fvars = List.fold_left add env.fvars vars }

let var_decl_to_string (env : fmt_env) (v : fvar) : string =
  PrintPure.fvar_to_string env v ^ " : " ^ PrintPure.ty_to_string env false v.ty

let texpr_to_string (env : fmt_env) (indent : string) (e : texpr) : string =
  PrintPure.texpr_to_string env false indent "  " e

let update_to_string (env : fmt_env) (indent : string) (u : update) : string =
  indent
  ^ PrintPure.fvar_id_to_string env u.field
  ^ " := "
  ^ texpr_to_string env (indent ^ "  ") u.value

let rec guard_to_string (env : fmt_env) (indent : string) (g : guard) : string =
  let sub g = "(" ^ guard_to_string env indent g ^ ")" in
  match g with
  | Atom e -> texpr_to_string env indent e
  | Not g -> "!" ^ sub g
  | And [] -> "true"
  | Or [] -> "false"
  | And gs -> String.concat " && " (List.map sub gs)
  | Or gs -> String.concat " || " (List.map sub gs)

let updates_to_string (env : fmt_env) (indent : string) (us : update list) :
    string =
  match us with
  | [] -> indent ^ "(none)"
  | _ -> String.concat "\n" (List.map (update_to_string env indent) us)

let action_to_string (env : fmt_env) (a : action) : string =
  let params =
    String.concat ", "
      (List.map (fun (p : param) -> var_decl_to_string env p.pvar) a.params)
  in
  "  action " ^ a.name ^ " (" ^ params ^ ")\n    require "
  ^ guard_to_string env "    " a.guard
  ^ "\n    update\n"
  ^ updates_to_string env "      " a.updates

let model_to_string (env : fmt_env) (m : model) : string =
  let field_vars = List.map (fun (f : field) -> f.var) in
  let param_vars =
    List.concat_map (fun (a : action) ->
        List.map (fun (p : param) -> p.pvar) a.params)
  in
  let env =
    add_vars env (field_vars m.consts @ field_vars m.vars @ param_vars m.actions)
  in
  let decl kw (f : field) = "  " ^ kw ^ " " ^ var_decl_to_string env f.var in
  let inits =
    match m.inits with
    | [] -> [ "  init (none)" ]
    | _ ->
        List.map (fun i -> "  init\n" ^ updates_to_string env "    " i) m.inits
  in
  String.concat "\n"
    ([ "model " ^ m.name ]
    @ List.map (decl "const") m.consts
    @ List.map (decl "var") m.vars
    @ inits
    @ List.map (action_to_string env) m.actions)
