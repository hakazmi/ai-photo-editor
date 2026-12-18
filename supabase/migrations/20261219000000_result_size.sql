-- B7: the generated result as stored (Gemini's bytes, never re-encoded): pixel size and file size.
alter table app.jobs add column if not exists result_width integer;
alter table app.jobs add column if not exists result_height integer;
alter table app.jobs add column if not exists result_bytes integer;
