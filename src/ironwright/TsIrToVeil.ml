(** Emission: from the TS-IR to a Veil module (phase 2 of {!PureToVeil}).

    Prints a {!TsIr} model as a Veil module, a Lean file written next to
    Aeneas's Lean output. Reuses the Lean extraction (names, types and Pure
    expressions are printed as {!Extract} prints them). *)

open ExtractBase

(** Not implemented yet: writes nothing. *)
let emit (_ctx : extraction_ctx) (_model : TsIr.model) : unit = ()
