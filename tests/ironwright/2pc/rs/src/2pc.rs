//! This module implements a subset of the two phase commit specification presented in the paper
//! ["Consensus on Transaction Commit"](https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/tr-2003-96.pdf)
//! by Jim Gray and Leslie Lamport.

use stateright::report::WriteReporter;
use stateright::{Checker, Model, Property, Representative, Rewrite, RewritePlan};
use std::collections::BTreeSet;
use std::hash::Hash;
use std::ops::Range;

type R = usize; // represented by integers in 0..N-1

#[derive(Clone)]
struct TwoPhaseSys {
    pub rms: Range<R>,
}

#[derive(Clone, Debug, Eq, Hash, PartialEq)]
struct TwoPhaseState {
    rm_state: Vec<RmState>, // map from each RM
    tm_state: TmState,
    tm_prepared: Vec<bool>, // map from each RM
    msgs: BTreeSet<Message>,
}

#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
enum Message {
    Prepared { rm: R },
    Commit,
    Abort,
}

#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
enum RmState {
    Working,
    Prepared,
    Committed,
    Aborted,
}

#[derive(Clone, Debug, Eq, Hash, PartialEq)]
enum TmState {
    Init,
    Committed,
    Aborted,
}

#[derive(Clone, Debug, PartialEq)]
enum Action {
    TmRcvPrepared(R),
    TmCommit,
    TmAbort,
    RmPrepare(R),
    RmChooseToAbort(R),
    RmRcvCommitMsg(R),
    RmRcvAbortMsg(R),
}

impl Model for TwoPhaseSys {
    type State = TwoPhaseState;
    type Action = Action;

    fn init_states(&self) -> Vec<Self::State> {
        vec![TwoPhaseState {
            rm_state: self.rms.clone().map(|_| RmState::Working).collect(),
            tm_state: TmState::Init,
            tm_prepared: self.rms.clone().map(|_| false).collect(),
            msgs: Default::default(),
        }]
    }

    fn actions(&self, state: &Self::State, actions: &mut Vec<Self::Action>) {
        if state.tm_state == TmState::Init && state.tm_prepared.iter().all(|p| *p) {
            actions.push(Action::TmCommit);
        }
        if state.tm_state == TmState::Init {
            actions.push(Action::TmAbort);
        }
        for rm in self.rms.clone() {
            if state.tm_state == TmState::Init && state.msgs.contains(&Message::Prepared { rm }) {
                actions.push(Action::TmRcvPrepared(rm));
            }
            if state.rm_state.get(rm) == Some(&RmState::Working) {
                actions.push(Action::RmPrepare(rm));
            }
            if state.rm_state.get(rm) == Some(&RmState::Working) {
                actions.push(Action::RmChooseToAbort(rm));
            }
            if state.msgs.contains(&Message::Commit) {
                actions.push(Action::RmRcvCommitMsg(rm));
            }
            if state.msgs.contains(&Message::Abort) {
                actions.push(Action::RmRcvAbortMsg(rm));
            }
        }

        // NOTE: the following lines are only for testing the extraction script. 
        // they should not be a part of the two phase commit protocol.
        // 1. add a separate if block for Action::TmCommit to see if the precondition contains "or"
        if state.tm_state == TmState::Committed {
            actions.push(Action::TmCommit);
        }
        // 2. use variable to represent the conditional
        let should_abort = state.tm_state == TmState::Committed;
        if should_abort {
            actions.push(Action::TmAbort);
        }

    }

    fn next_state(&self, last_state: &Self::State, action: Self::Action) -> Option<Self::State> {
        let mut state = last_state.clone();
        match action {
            Action::TmRcvPrepared(rm) => {
                state.tm_prepared[rm] = true;
            }
            Action::TmCommit => {
                state.tm_state = TmState::Committed;
                state.msgs.insert(Message::Commit);
            }
            Action::TmAbort => {
                state.tm_state = TmState::Aborted;
                state.msgs.insert(Message::Abort);
            }
            Action::RmPrepare(rm) => {
                state.rm_state[rm] = RmState::Prepared;
                state.msgs.insert(Message::Prepared { rm });
            }
            Action::RmChooseToAbort(rm) => {
                state.rm_state[rm] = RmState::Aborted;
            }
            Action::RmRcvCommitMsg(rm) => {
                state.rm_state[rm] = RmState::Committed;
            }
            Action::RmRcvAbortMsg(rm) => {
                state.rm_state[rm] = RmState::Aborted;
            }
        }
        Some(state)
    }

    // fn properties(&self) -> Vec<Property<Self>> {
    //     vec![
    //         Property::<Self>::sometimes("abort agreement", |_, state| {
    //             state.rm_state.iter().all(|s| s == &RmState::Aborted)
    //         }),
    //         Property::<Self>::sometimes("commit agreement", |_, state| {
    //             state.rm_state.iter().all(|s| s == &RmState::Committed)
    //         }),
    //         Property::<Self>::always("consistent", |_, state| {
    //             !state.rm_state.iter().any(|s1| {
    //                 state
    //                     .rm_state
    //                     .iter()
    //                     .any(|s2| s1 == &RmState::Aborted && s2 == &RmState::Committed)
    //             })
    //         }),
    //     ]
    // }
}

// Implementing this trait enables symmetry reduction to speed up model checking (optional).
// impl Representative for TwoPhaseState {
//     fn representative(&self) -> Self {
//         let plan = RewritePlan::from_values_to_sort(&self.rm_state);
//         Self {
//             rm_state: plan.reindex(&self.rm_state),
//             tm_state: self.tm_state.clone(),
//             tm_prepared: plan.reindex(&self.tm_prepared),
//             msgs: self
//                 .msgs
//                 .iter()
//                 .map(|m| match m {
//                     Message::Prepared { rm } => Message::Prepared {
//                         rm: plan.rewrite(rm),
//                     },
//                     Message::Commit => Message::Commit,
//                     Message::Abort => Message::Abort,
//                 })
//                 .collect(),
//         }
//     }
// }

// impl<T> Rewrite<T> for RmState {
//     fn rewrite<S>(&self, _: &RewritePlan<T, S>) -> Self {
//         self.clone()
//     }
// }
