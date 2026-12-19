// A room of small notes: key -> (stamp, bytes). State layout, all little endian:
//   count u16, then per note: key u32, stamp u64, length u16, bytes.
// Merge keeps per key the note with the higher stamp (equal stamp: the larger bytes), so it does not depend on the order
// updates arrive in, and at most MAX_NOTES notes, the ones with the highest stamps. Notes are sorted by key in the encoding,
// which makes the state of every peer identical byte for byte once they have seen the same notes.
use freenet_stdlib::prelude::*;

const MAX_NOTES: usize = 32;
const MAX_NOTE: usize = 512;

#[derive(Clone, PartialEq, Eq)]
struct Note {
    key: u32,
    stamp: u64,
    data: Vec<u8>,
}

fn decode(bytes: &[u8]) -> Result<Vec<Note>, ContractError> {
    let bad = || ContractError::Other("bad room state".into());
    if bytes.is_empty() {
        return Ok(Vec::new());
    }
    if bytes.len() < 2 {
        return Err(bad());
    }
    let count = u16::from_le_bytes([bytes[0], bytes[1]]) as usize;
    let mut at = 2;
    let mut notes = Vec::new();
    for _ in 0..count {
        if at + 14 > bytes.len() {
            return Err(bad());
        }
        let key = u32::from_le_bytes(bytes[at..at + 4].try_into().unwrap());
        let stamp = u64::from_le_bytes(bytes[at + 4..at + 12].try_into().unwrap());
        let length = u16::from_le_bytes([bytes[at + 12], bytes[at + 13]]) as usize;
        at += 14;
        if length > MAX_NOTE || at + length > bytes.len() {
            return Err(bad());
        }
        notes.push(Note { key, stamp, data: bytes[at..at + length].to_vec() });
        at += length;
    }
    if at != bytes.len() {
        return Err(bad());
    }
    Ok(notes)
}

fn encode(notes: &[Note]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&(notes.len() as u16).to_le_bytes());
    for n in notes {
        out.extend_from_slice(&n.key.to_le_bytes());
        out.extend_from_slice(&n.stamp.to_le_bytes());
        out.extend_from_slice(&(n.data.len() as u16).to_le_bytes());
        out.extend_from_slice(&n.data);
    }
    out
}

fn merge(mut notes: Vec<Note>, incoming: Vec<Note>) -> Vec<Note> {
    for n in incoming {
        match notes.iter_mut().find(|m| m.key == n.key) {
            Some(m) => {
                if (n.stamp, &n.data) > (m.stamp, &m.data) {
                    *m = n;
                }
            }
            None => notes.push(n),
        }
    }
    notes.sort_by(|a, b| (b.stamp, b.key).cmp(&(a.stamp, a.key)));
    notes.truncate(MAX_NOTES);
    notes.sort_by_key(|n| n.key);
    notes
}

// The summary lists key and stamp only.
fn summary_of(notes: &[Note]) -> Vec<u8> {
    let mut out = Vec::new();
    for n in notes {
        out.extend_from_slice(&n.key.to_le_bytes());
        out.extend_from_slice(&n.stamp.to_le_bytes());
    }
    out
}

pub struct Contract;

#[contract]
impl ContractInterface for Contract {
    fn validate_state(_p: Parameters<'static>, state: State<'static>, _r: RelatedContracts<'static>) -> Result<ValidateResult, ContractError> {
        decode(state.as_ref())?;
        Ok(ValidateResult::Valid)
    }

    fn update_state(_p: Parameters<'static>, state: State<'static>, data: Vec<UpdateData<'static>>) -> Result<UpdateModification<'static>, ContractError> {
        let mut notes = decode(state.as_ref())?;
        for ud in data {
            match ud {
                UpdateData::State(s) => notes = merge(notes, decode(s.as_ref())?),
                UpdateData::Delta(d) => notes = merge(notes, decode(d.as_ref())?),
                UpdateData::StateAndDelta { state, delta } => {
                    notes = merge(notes, decode(state.as_ref())?);
                    notes = merge(notes, decode(delta.as_ref())?);
                }
                _ => {}
            }
        }
        Ok(UpdateModification::valid(State::from(encode(&notes))))
    }

    fn summarize_state(_p: Parameters<'static>, state: State<'static>) -> Result<StateSummary<'static>, ContractError> {
        Ok(StateSummary::from(summary_of(&decode(state.as_ref())?)))
    }

    fn get_state_delta(_p: Parameters<'static>, state: State<'static>, summary: StateSummary<'static>) -> Result<StateDelta<'static>, ContractError> {
        let notes = decode(state.as_ref())?;
        let s = summary.as_ref();
        let mut known = Vec::new();
        for c in s.chunks_exact(12) {
            known.push((u32::from_le_bytes(c[..4].try_into().unwrap()), u64::from_le_bytes(c[4..].try_into().unwrap())));
        }
        let newer: Vec<Note> = notes
            .into_iter()
            .filter(|n| !known.iter().any(|(k, st)| *k == n.key && *st >= n.stamp))
            .collect();
        Ok(StateDelta::from(encode(&newer)))
    }
}
