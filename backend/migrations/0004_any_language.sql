-- A card holds a word of the language that is learned and its meaning, whichever languages these are.
alter table card rename column german to target;
alter table card rename column english to meaning;
alter table turn rename column english to meaning;
update conversation set report = replace(replace(report::text, '"german"', '"target"'),
  '"english"', '"meaning"')::jsonb where report is not null;
