//! The shapes of a module that the client has to read besides a plain table: a primary key, a unique column and an index, views, procedures, an event table and a scheduled reducer.
//! `shapes_session_test.odin` publishes it (bin/shapes-rs.wasm, `odin run spacetimedb/tool/setup`, needs Rust).

use spacetimedb::{AnonymousViewContext, ProcedureContext, ReducerContext, ScheduleAt, SpacetimeType, Table};
use std::time::Duration;

#[spacetimedb::table(accessor = score, public)]
pub struct Score {
    #[primary_key]
    #[auto_inc]
    id: u64,
    #[unique]
    name: String,
    points: u32,
    #[index(btree)]
    team: u32,
}

/// The scores of team 1, read through the index
#[spacetimedb::view(accessor = first_team, public)]
fn first_team(ctx: &AnonymousViewContext) -> Vec<Score> {
    ctx.db.score().team().filter(1u32).collect()
}

/// The first score of team 2, when there is one: a view of at most one row
#[spacetimedb::view(accessor = second_team_first, public)]
fn second_team_first(ctx: &AnonymousViewContext) -> Option<Score> {
    ctx.db.score().team().filter(2u32).next()
}

#[derive(SpacetimeType)]
pub struct TeamTotal {
    players: u32,
    points: u64,
}

/// What a team has, computed by the module: a procedure answers with a value
#[spacetimedb::procedure]
pub fn team_total(ctx: &mut ProcedureContext, team: u32) -> TeamTotal {
    ctx.with_tx(|tx| {
        let mut total = TeamTotal { players: 0, points: 0 };
        for score in tx.db.score().team().filter(team) {
            total.players += 1;
            total.points += u64::from(score.points);
        }
        total
    })
}

/// A procedure that answers with nothing
#[spacetimedb::procedure]
pub fn ping(_ctx: &mut ProcedureContext) {}

/// Rows that are told once and not kept
#[spacetimedb::table(accessor = shout, public, event)]
pub struct Shout {
    text: String,
}

#[spacetimedb::table(accessor = reminder, scheduled(remind))]
pub struct Reminder {
    #[primary_key]
    #[auto_inc]
    scheduled_id: u64,
    scheduled_at: ScheduleAt,
    text: String,
}

#[spacetimedb::reducer]
pub fn set_score(ctx: &ReducerContext, name: String, points: u32, team: u32) {
    match ctx.db.score().name().find(&name) {
        Some(score) => {
            ctx.db.score().id().update(Score { points, team, ..score });
        }
        None => {
            ctx.db.score().insert(Score { id: 0, name, points, team });
        }
    }
}

#[spacetimedb::reducer]
pub fn say(ctx: &ReducerContext, text: String) {
    ctx.db.shout().insert(Shout { text });
}

#[spacetimedb::reducer]
pub fn say_later(ctx: &ReducerContext, milliseconds: u64, text: String) {
    let at = ctx.timestamp + Duration::from_millis(milliseconds);
    ctx.db.reminder().insert(Reminder { scheduled_id: 0, scheduled_at: ScheduleAt::Time(at), text });
}

#[spacetimedb::reducer]
pub fn remind(ctx: &ReducerContext, reminder: Reminder) {
    ctx.db.shout().insert(Shout { text: reminder.text });
}
