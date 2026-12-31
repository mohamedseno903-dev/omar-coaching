-- Omar Coaching: Supabase schema
-- Run this entire file in Supabase Dashboard > SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  age integer not null check (age between 10 and 90),
  gender text not null check (gender in ('male','female')),
  phone text not null unique,
  created_at timestamptz not null default now()
);

create table if not exists public.admins (
  id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.admins a where a.id = (select auth.uid()));
$$;

create table if not exists public.packages (
  id text primary key,
  months integer not null check (months > 0),
  old numeric(10,2) not null check (old >= 0),
  price numeric(10,2) not null check (price >= 0)
);

insert into public.packages (id, months, old, price) values
  ('silver', 1, 200, 200),
  ('diamond', 1, 500, 500),
  ('elite', 2, 800, 800),
  ('ultimate', 3, 1000, 1000)
on conflict (id) do update set months = excluded.months, old = excluded.old, price = excluded.price;

create table if not exists public.texts (
  key text primary key,
  ar text not null,
  en text not null
);

create table if not exists public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  package_id text not null references public.packages(id),
  amount numeric(10,2) not null default 0,
  method text not null check (method in ('instapay','vodafone')),
  sender text not null,
  receipt_path text not null,
  status text not null default 'pending' check (status in ('pending','active','rejected')),
  start_date date,
  end_date date,
  created_at timestamptz not null default now()
);

create or replace function public.set_subscription_amount()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  select p.price into new.amount from public.packages p where p.id = new.package_id;
  if new.amount is null then
    raise exception 'Unknown package';
  end if;
  new.user_id := coalesce(new.user_id, (select auth.uid()));
  new.status := 'pending';
  return new;
end;
$$;

drop trigger if exists set_subscription_amount_before_insert on public.subscriptions;
create trigger set_subscription_amount_before_insert
before insert on public.subscriptions
for each row execute function public.set_subscription_amount();

create or replace function public.create_profile_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, age, gender, phone)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name',''),
    coalesce((new.raw_user_meta_data->>'age')::integer, 18),
    coalesce(new.raw_user_meta_data->>'gender','male'),
    coalesce(new.raw_user_meta_data->>'phone','')
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_profile on auth.users;
create trigger on_auth_user_created_profile
after insert on auth.users
for each row execute function public.create_profile_for_new_user();

alter table public.profiles enable row level security;
alter table public.admins enable row level security;
alter table public.packages enable row level security;
alter table public.texts enable row level security;
alter table public.subscriptions enable row level security;

drop policy if exists "profiles_read_own_or_admin" on public.profiles;
create policy "profiles_read_own_or_admin" on public.profiles
for select to authenticated using (id = (select auth.uid()) or public.is_admin());
drop policy if exists "profiles_update_own_or_admin" on public.profiles;
create policy "profiles_update_own_or_admin" on public.profiles
for update to authenticated using (id = (select auth.uid()) or public.is_admin())
with check (id = (select auth.uid()) or public.is_admin());

drop policy if exists "admins_read_own_or_admin" on public.admins;
create policy "admins_read_own_or_admin" on public.admins
for select to authenticated using (id = (select auth.uid()) or public.is_admin());

drop policy if exists "packages_read_all" on public.packages;
create policy "packages_read_all" on public.packages
for select to anon, authenticated using (true);
drop policy if exists "packages_admin_write" on public.packages;
create policy "packages_admin_write" on public.packages
for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "texts_read_all" on public.texts;
create policy "texts_read_all" on public.texts
for select to anon, authenticated using (true);
drop policy if exists "texts_admin_write" on public.texts;
create policy "texts_admin_write" on public.texts
for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "subscriptions_read_own_or_admin" on public.subscriptions;
create policy "subscriptions_read_own_or_admin" on public.subscriptions
for select to authenticated using (user_id = (select auth.uid()) or public.is_admin());
drop policy if exists "subscriptions_insert_own_pending" on public.subscriptions;
create policy "subscriptions_insert_own_pending" on public.subscriptions
for insert to authenticated
with check (user_id = (select auth.uid()) and status = 'pending');
drop policy if exists "subscriptions_admin_update" on public.subscriptions;
create policy "subscriptions_admin_update" on public.subscriptions
for update to authenticated using (public.is_admin()) with check (public.is_admin());

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('receipts', 'receipts', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = false, file_size_limit = 5242880,
  allowed_mime_types = array['image/jpeg','image/png','image/webp'];

drop policy if exists "receipt_upload_own_folder" on storage.objects;
create policy "receipt_upload_own_folder" on storage.objects
for insert to authenticated
with check (bucket_id = 'receipts' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "receipt_admin_read" on storage.objects;
create policy "receipt_admin_read" on storage.objects
for select to authenticated
using (bucket_id = 'receipts' and public.is_admin());

-- After creating your own account in the site, promote it to admin:
-- insert into public.admins (id)
-- select id from auth.users where email = 'YOUR_PHONE@phone.omarsaad.app';
