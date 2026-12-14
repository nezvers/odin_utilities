//! The shapes of a module that the client has to read besides a plain table: a primary key, a unique column and an index, a view, an event table and a scheduled reducer.
//! `shapes_session_test.odin` publishes it (bin/shapes-rs.wasm, `odin run spacetimedb/tool/setup`, needs Rust).

use spacetimedb::{AnonymousViewContext, ReducerContext, ScheduleAt, Table};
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
