-- Immutable versions keep independent devices from overwriting one another.
create table public.takeone_versions (
    id uuid primary key,
    owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
    project_id uuid not null,
    name text not null,
    stage text not null check (stage in ('draft', 'finished')),
    manifest jsonb not null check (jsonb_typeof(manifest) = 'object'),
    created_at timestamptz not null default now()
);
create index takeone_versions_owner_created on public.takeone_versions(owner_id, created_at desc, id desc);
alter table public.takeone_versions enable row level security;
revoke all on public.takeone_versions from public, anon, authenticated;
grant select, insert on public.takeone_versions to authenticated;
create policy "Read own TakeOne versions" on public.takeone_versions
    for select to authenticated using ((select auth.uid()) = owner_id);
create policy "Save own TakeOne versions" on public.takeone_versions
    for insert to authenticated with check ((select auth.uid()) = owner_id);

insert into storage.buckets (id, name, public) values ('takeone-media', 'takeone-media', false);
create policy "Read own TakeOne media" on storage.objects for select to authenticated
    using (bucket_id = 'takeone-media' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "Add own TakeOne media" on storage.objects for insert to authenticated
    with check (bucket_id = 'takeone-media' and name ~ ('^' || (select auth.uid())::text || '/[a-f0-9]{64}$'));
