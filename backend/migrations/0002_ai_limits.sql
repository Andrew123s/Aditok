-- A provider that is at its limit is not broken, so it is recorded separately.
alter table ai_call drop constraint ai_call_outcome_check;
alter table ai_call add constraint ai_call_outcome_check
  check (outcome in ('ok', 'error', 'timeout', 'bad_output', 'limited'));
