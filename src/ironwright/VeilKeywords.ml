(* The keywords of the Veil DSL (verse-lab/veil b1128cc5), as documented in
   [docs/DSL-Reference.md] and [docs/Distributed-DSL.md]: the ones shaped like
   identifiers, which cannot name a variable inside a [veil module]. The
   keywords that are also Lean keywords ([do], [from], [repeat], [while]) are
   reserved with Lean's (LeanKeywords). A token Veil reserves but does not
   document is added (last group) when we need it. *)

let veil_keywords : string list =
  [
    (* DSL-Reference.md *)
    "action";
    "actions";
    "after_init";
    "any";
    "assert";
    "assume";
    "assumption";
    "certify";
    "Enabled";
    "enum";
    "function";
    "ghost";
    "immutable";
    "individual";
    "instantiate";
    "invariant";
    "module";
    "mutable";
    "only";
    "param";
    "pick";
    "procedure";
    "prove_temporal_by";
    "prove_veil_invariant_goal";
    "relation";
    "require";
    "safety";
    "sat";
    "temporal";
    "theory";
    "trace";
    "transition";
    "trusted";
    "type";
    "unsat";
    "veil";
    "veil_decl";
    (* Distributed-DSL.md (the statements are reserved only in a module that
       declares a network), with the model checker's clauses it mentions *)
    "broadcast";
    "halt";
    "message";
    "network";
    "next_round";
    "program";
    "received";
    "recv";
    "send";
    "state_constraint";
    "termination";
    "to";
    "var";
    (* Reserved by Veil, but not documented *)
    "ensures";
    "exists?";
    "forall?";
    "requires";
  ]
