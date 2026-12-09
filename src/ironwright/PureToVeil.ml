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

let translate (ctx : extraction_ctx) : unit =
  try
    (* Phase 1: Pure to TS-IR *)
    let model =
      PureToTsIr.translate_model ctx.trans_ctx ctx.trans_types
        ctx.trans_trait_decls ctx.trans_trait_impls ctx.trans_funs
    in
    [%linfo
      "TS-IR of the Stateright model:\n"
      ^ PrintTsIr.model_to_string
          (TranslateCore.trans_ctx_to_pure_fmt_env ctx.trans_ctx)
          model];
    (* Phase 2: TS-IR to Veil *)
    TsIrToVeil.emit ctx model
  with Errors.CFailure error ->
    [%warn_opt_span] error.span
      ("Veil mode: no Veil module for this crate: " ^ error.msg)
