(** The Ironwright compiler (Veil mode): from Pure to a Veil module.

    Translates the crate's implementation of [stateright::Model] in two phases:
    + Pure to TS-IR ({!PureToTsIr}): analyze the model's methods, after all the
      micro-passes, into a transition system ({!TsIr});
    + TS-IR to Veil ({!TsIrToVeil}): print the transition system as a Veil
      module.

    Veil module is an extra file that imports the Lean output. Hence Veil mode
    never changes the Lean output: if the translation fails, there is only no
    Veil module. *)

open ExtractBase

let log = Logging.ironwright_log

(** Translate the crate's Stateright model to a Veil module, written to
    [filename]. [imports] are the Lean modules of the crate the Veil module
    uses, and [namespace] the namespace of their definitions. Returns [true] if
    the Veil module was written. *)
let translate (ctx : extraction_ctx) ~(filename : string)
    ~(imports : string list) ~(namespace : string) : bool =
  try
    (* Phase 1: Pure to TS-IR *)
    let model, span =
      PureToTsIr.translate_model ctx.trans_ctx ctx.trans_types
        ctx.trans_trait_decls ctx.trans_trait_impls ctx.trans_funs
    in
    [%linfo
      "TS-IR of the Stateright model:\n"
      ^ PrintTsIr.model_to_string
          (TranslateCore.trans_ctx_to_pure_fmt_env ctx.trans_ctx)
          model];
    (* Phase 2: TS-IR to Veil *)
    TsIrToVeil.emit ctx ~span ~filename ~imports ~namespace model;
    true
  with Errors.CFailure error ->
    [%warn_opt_span] error.span
      ("Veil mode: no Veil module for this crate: " ^ error.msg);
    false

(** The Lean version of the libraries below. *)
let lean_toolchain = "leanprover/lean4:v4.35.0"

(** Aeneas's Lean library, at the last Aeneas commit on [lean_toolchain] (its
    [backends/lean] is the one of the [ironwright] branch). It brings Mathlib.
*)
let aeneas_require =
  "require aeneas from git \"https://github.com/AeneasVerif/aeneas\"\n\
  \  @ \"5a392f4b80a4d0d05abc240eb2a7fa70622a9a35\" / \"backends/lean\""

(** Veil, on [lean_toolchain]. *)
let veil_require =
  "require veil from git \"https://github.com/verse-lab/veil\"\n\
  \  @ \"b1128cc5e0df337443b268e3c78dd2aaabf2706e\""

(** Write the [lakefile.lean] and [lean-toolchain] of a Lean project which
    builds the Lean module [root] (and the modules it imports) with Aeneas's
    library and Veil. Replaces Aeneas's default lakefile in Veil mode. *)
let write_lakefile ~(dest_dir : string) ~(package_name : string)
    ~(lib_name : string) ~(root : string) : unit =
  let write (name : string) (content : string) =
    let filename = Filename.concat dest_dir name in
    let out = open_out filename in
    output_string out content;
    close_out out;
    log#linfo (lazy ("Generated: " ^ filename))
  in
  write "lakefile.lean"
    (String.concat "\n"
       [
         "import Lake";
         "open Lake DSL";
         "";
         aeneas_require;
         veil_require;
         "";
         "package «" ^ package_name ^ "» {}";
         "";
         "@[default_target]";
         "lean_lib «" ^ lib_name ^ "» where";
         "  roots := #[`" ^ root ^ "]";
         "";
       ]);
  write "lean-toolchain" (lean_toolchain ^ "\n")
