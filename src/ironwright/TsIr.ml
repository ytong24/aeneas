(** The transition-system IR (TS-IR) of the Ironwright compiler.

    Describes a Stateright model as a transition system: its state, its actions,
    the guard of each action, and the update of each state field under each
    action. Types and expressions are Pure's ({!Pure.ty}, {!Pure.texpr}). *)

open Pure

type field = {
  field_id : field_id;  (** Its position in the Rust struct. *)
  var : fvar;
      (** The variable that stands for the field in Pure expressions: its
          basename is the field's Rust name, and its type the field's type. *)
}
[@@deriving show]

type update = { field : fvar_id; value : texpr } [@@deriving show]

(** An initial state, as one of the states [init_states] returns. *)
type init = update list [@@deriving show]

type param = {
  pvar : fvar;  (** The parameter; its type is the payload field's type. *)
}
[@@deriving show]

(** A guard: a formula over Pure expressions of type [bool] (or [Result bool]).
*)
type guard =
  | Atom of texpr
  | Not of guard
  | And of guard list  (** [And []] is true. *)
  | Or of guard list  (** [Or []] is false. *)
[@@deriving show]

(** An action: one variant of the model's [Action] enum. *)
type action = {
  variant_id : variant_id;
  name : string;  (** The variant's name. *)
  params : param list;  (** The variant's payload. *)
  guard : guard;
      (** When the action is enabled: the paths of [actions] that push this
          variant (a disjunction if it is pushed in several places) *)
  updates : update list;
      (** At most one per state field; the fields not listed are unchanged.
          Every value is computed from the state before the action, as
          Stateright's [next_state] computes the next state from [last_state].
      *)
}
[@@deriving show]

(** A Stateright model: an impl of [stateright::Model]. *)
type model = {
  name : string;  (** The Rust name of the type implementing [Model]. *)
  consts : field list;  (** The fields of [self], which no method modifies. *)
  vars : field list;  (** The fields of [Model::State]. *)
  inits : init list;  (** One per state returned by [init_states]. *)
  actions : action list;  (** One per variant of [Model::Action]. *)
}
[@@deriving show]
