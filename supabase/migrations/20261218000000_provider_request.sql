-- B5: what the worker sent to the image provider (shape only: model id, prompt length + hash, image sizes, aspect
-- ratio; never prompt text or image bytes) and the provider's token usage with an estimated cost.
alter table app.jobs add column if not exists request_shape jsonb;
alter table app.jobs add column if not exists input_tokens integer;
alter table app.jobs add column if not exists output_tokens integer;
alter table app.jobs add column if not exists thinking_tokens integer;
alter table app.jobs add column if not exists est_cost_usd numeric(12, 6);
