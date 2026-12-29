-- Plant Bioinformatics Lab homepage: database schema
-- Run this whole file once in the Supabase SQL Editor. It is safe to run again.

-- 1. Accounts -----------------------------------------------------------------
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  name text not null,
  email text not null,
  role text not null default 'member' check (role in ('member', 'admin')),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  position text not null default '',
  created_at timestamptz not null default now()
);
alter table public.profiles add column if not exists position text not null default '';

-- Every new sign-up gets a profile that waits for approval.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, email, position)
  values (
    new.id,
    coalesce(nullif(new.raw_user_meta_data ->> 'name', ''), split_part(new.email, '@', 1)),
    new.email,
    coalesce(new.raw_user_meta_data ->> 'position', '')
  );
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.is_approved()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and status = 'approved');
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and status = 'approved' and role = 'admin');
$$;

-- These helpers are only for the access rules below, not for calling from outside.
revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.is_approved() from public, anon;
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_approved() to authenticated;
grant execute on function public.is_admin() to authenticated;

-- 2. Supply requests ----------------------------------------------------------
create table if not exists public.supplies (
  id bigint generated always as identity primary key,
  category text not null,
  item text not null,
  spec text not null default '',
  unit_price numeric not null check (unit_price >= 0),
  quantity integer not null check (quantity > 0),
  link text not null check (link ~* '^https?://'),
  vendor text not null,
  ordered boolean not null default false,
  received boolean not null default false,
  requester uuid not null default auth.uid() references public.profiles (id),
  created_at timestamptz not null default now()
);

-- 3. Calendar: leave requests and member schedules ----------------------------
create table if not exists public.events (
  id bigint generated always as identity primary key,
  type text not null check (type in ('leave', 'schedule')),
  title text not null default '',
  start_date date not null,
  end_date date not null,
  member uuid not null default auth.uid() references public.profiles (id),
  status text not null default 'none' check (status in ('none', 'pending', 'approved', 'rejected')),
  created_at timestamptz not null default now(),
  check (end_date >= start_date)
);

-- 4. Member profiles shown on the public Members page ---------------------------
create table if not exists public.members (
  id bigint generated always as identity primary key,
  name text not null,
  position text not null,
  status text not null default 'Current' check (status in ('Current', 'Alumni')),
  topic text not null default '',
  email text not null default '',
  photo text not null default '',
  created_at timestamptz not null default now()
);

insert into public.members (name, position, status, email)
select 'Sae Hyun Lee, Ph.D.', 'Professor', 'Current', 'saehyun.lee@kangwon.ac.kr'
where not exists (select 1 from public.members);

-- 5. Access rules ---------------------------------------------------------------
alter table public.profiles enable row level security;
alter table public.supplies enable row level security;
alter table public.events enable row level security;
alter table public.members enable row level security;

grant usage on schema public to anon, authenticated;
grant select on public.members to anon, authenticated;
grant insert, update, delete on public.members to authenticated;
grant select, update, delete on public.profiles to authenticated;
grant select, insert, update, delete on public.supplies to authenticated;
grant select, insert, update, delete on public.events to authenticated;

-- profiles: you see your own row; approved members see everyone; only admins change or remove accounts
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_approved());
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete on public.profiles for delete to authenticated
  using (public.is_admin());

-- supplies: approved members read and add; admins mark ordered and received;
-- a requester may delete an own request that is not ordered yet
drop policy if exists supplies_select on public.supplies;
create policy supplies_select on public.supplies for select to authenticated
  using (public.is_approved());
drop policy if exists supplies_insert on public.supplies;
create policy supplies_insert on public.supplies for insert to authenticated
  with check (public.is_approved() and requester = auth.uid() and not ordered and not received);
drop policy if exists supplies_update on public.supplies;
create policy supplies_update on public.supplies for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists supplies_delete on public.supplies;
create policy supplies_delete on public.supplies for delete to authenticated
  using (public.is_admin() or (requester = auth.uid() and not ordered));

-- events: approved members read and add their own; a leave request starts as pending;
-- admins approve or decline; members delete their own
drop policy if exists events_select on public.events;
create policy events_select on public.events for select to authenticated
  using (public.is_approved());
drop policy if exists events_insert on public.events;
create policy events_insert on public.events for insert to authenticated
  with check (
    public.is_approved() and member = auth.uid()
    and ((type = 'leave' and status = 'pending') or (type = 'schedule' and status = 'none'))
  );
drop policy if exists events_update on public.events;
create policy events_update on public.events for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists events_delete on public.events;
create policy events_delete on public.events for delete to authenticated
  using (public.is_admin() or member = auth.uid());

-- members: everyone reads; only admins edit
drop policy if exists members_select on public.members;
create policy members_select on public.members for select to anon, authenticated
  using (true);
drop policy if exists members_insert on public.members;
create policy members_insert on public.members for insert to authenticated
  with check (public.is_admin());
drop policy if exists members_update on public.members;
create policy members_update on public.members for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists members_delete on public.members;
create policy members_delete on public.members for delete to authenticated
  using (public.is_admin());

-- 6. Photo gallery (no longer used by the site, kept so existing databases match) --
create table if not exists public.photos (
  id bigint generated always as identity primary key,
  album text not null,
  caption text not null default '',
  path text not null,
  thumb_path text not null,
  uploaded_by uuid not null default auth.uid() references public.profiles (id),
  created_at timestamptz not null default now()
);
alter table public.photos enable row level security;
grant select, insert, delete on public.photos to authenticated;

drop policy if exists photos_select on public.photos;
create policy photos_select on public.photos for select to authenticated
  using (public.is_approved());
drop policy if exists photos_insert on public.photos;
create policy photos_insert on public.photos for insert to authenticated
  with check (public.is_approved() and uploaded_by = auth.uid());
drop policy if exists photos_delete on public.photos;
create policy photos_delete on public.photos for delete to authenticated
  using (public.is_admin() or uploaded_by = auth.uid());

-- Private storage bucket. Files live in a folder named after the uploader's account id.
insert into storage.buckets (id, name, public) values ('gallery', 'gallery', false)
on conflict (id) do nothing;

drop policy if exists gallery_read on storage.objects;
create policy gallery_read on storage.objects for select to authenticated
  using (bucket_id = 'gallery' and public.is_approved());
drop policy if exists gallery_insert on storage.objects;
create policy gallery_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'gallery' and public.is_approved() and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists gallery_delete on storage.objects;
create policy gallery_delete on storage.objects for delete to authenticated
  using (bucket_id = 'gallery' and (public.is_admin() or (storage.foldername(name))[1] = auth.uid()::text));

-- 7. Site settings (for example the Google Calendar shown on the Calendar page) --
create table if not exists public.settings (
  key text primary key,
  value text not null default ''
);
alter table public.settings enable row level security;
grant select, insert, update on public.settings to authenticated;

drop policy if exists settings_select on public.settings;
create policy settings_select on public.settings for select to authenticated
  using (public.is_approved());
drop policy if exists settings_insert on public.settings;
create policy settings_insert on public.settings for insert to authenticated
  with check (public.is_admin());
drop policy if exists settings_update on public.settings;
create policy settings_update on public.settings for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- 8. Publication list shown on the public Publications page -------------------
create table if not exists public.publications (
  id bigint generated always as identity primary key,
  title text not null,
  authors text not null default '',
  venue text not null default '',
  year integer not null,
  month integer not null default 1 check (month between 1 and 12),
  kind text not null default 'Article' check (kind in ('Article', 'Preprint')),
  note text not null default '',
  url text not null default '',
  created_at timestamptz not null default now()
);
alter table public.publications enable row level security;
grant select on public.publications to anon, authenticated;
grant insert, update, delete on public.publications to authenticated;

drop policy if exists publications_select on public.publications;
create policy publications_select on public.publications for select to anon, authenticated
  using (true);
drop policy if exists publications_insert on public.publications;
create policy publications_insert on public.publications for insert to authenticated
  with check (public.is_admin());
drop policy if exists publications_update on public.publications;
create policy publications_update on public.publications for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists publications_delete on public.publications;
create policy publications_delete on public.publications for delete to authenticated
  using (public.is_admin());

-- 9. Lab news: everyone reads, approved members write --------------------------
create table if not exists public.news (
  id bigint generated always as identity primary key,
  title text not null,
  body text not null,
  author uuid not null default auth.uid() references public.profiles (id),
  author_name text not null default '',
  image_path text not null default '',
  created_at timestamptz not null default now()
);
alter table public.news add column if not exists image_path text not null default '';
alter table public.news enable row level security;
grant select on public.news to anon, authenticated;
grant insert, update, delete on public.news to authenticated;

drop policy if exists news_select on public.news;
create policy news_select on public.news for select to anon, authenticated
  using (true);
drop policy if exists news_insert on public.news;
create policy news_insert on public.news for insert to authenticated
  with check (public.is_approved() and author = auth.uid());
drop policy if exists news_update on public.news;
create policy news_update on public.news for update to authenticated
  using (public.is_admin() or author = auth.uid()) with check (public.is_admin() or author = auth.uid());
drop policy if exists news_delete on public.news;
create policy news_delete on public.news for delete to authenticated
  using (public.is_admin() or author = auth.uid());

-- 10. Text on the public pages that the administrator can edit -----------------
create table if not exists public.site_content (
  key text primary key,
  value text not null default ''
);
alter table public.site_content enable row level security;
grant select on public.site_content to anon, authenticated;
grant insert, update, delete on public.site_content to authenticated;

drop policy if exists site_content_select on public.site_content;
create policy site_content_select on public.site_content for select to anon, authenticated
  using (true);
drop policy if exists site_content_insert on public.site_content;
create policy site_content_insert on public.site_content for insert to authenticated
  with check (public.is_admin());
drop policy if exists site_content_update on public.site_content;
create policy site_content_update on public.site_content for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists site_content_delete on public.site_content;
create policy site_content_delete on public.site_content for delete to authenticated
  using (public.is_admin());

-- 11. Photos for news posts: public to read, approved members upload -----------
insert into storage.buckets (id, name, public) values ('news', 'news', true)
on conflict (id) do nothing;

drop policy if exists news_photo_insert on storage.objects;
create policy news_photo_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'news' and public.is_approved() and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists news_photo_delete on storage.objects;
create policy news_photo_delete on storage.objects for delete to authenticated
  using (bucket_id = 'news' and (public.is_admin() or (storage.foldername(name))[1] = auth.uid()::text));

-- 12. Approved accounts appear on the Members page automatically ---------------
alter table public.members add column if not exists account uuid unique references public.profiles (id) on delete set null;

create or replace function public.sync_member_from_profile()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'approved' then
    if exists (select 1 from public.members where account = new.id) then
      if tg_op = 'UPDATE' and (new.name is distinct from old.name or new.position is distinct from old.position) then
        update public.members
          set name = new.name,
              position = case when new.position <> '' then new.position else position end
          where account = new.id;
      end if;
    else
      update public.members set account = new.id
        where id = (select id from public.members where account is null and email <> '' and lower(email) = lower(new.email) order by id limit 1);
      if not found then
        insert into public.members (name, position, status, account)
        values (new.name, case when new.position <> '' then new.position else 'Intern' end, 'Current', new.id);
      end if;
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function public.sync_member_from_profile() from public, anon, authenticated;

drop trigger if exists profiles_sync_member on public.profiles;
create trigger profiles_sync_member
  after insert or update on public.profiles
  for each row execute function public.sync_member_from_profile();

-- 13. Korean names and self-service profile editing ----------------------------
-- These definitions replace the earlier versions of the same functions above.
alter table public.profiles add column if not exists name_ko text not null default '';
alter table public.members add column if not exists name_ko text not null default '';

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, name_ko, email, position)
  values (
    new.id,
    coalesce(nullif(new.raw_user_meta_data ->> 'name', ''), split_part(new.email, '@', 1)),
    coalesce(new.raw_user_meta_data ->> 'name_ko', ''),
    new.email,
    coalesce(new.raw_user_meta_data ->> 'position', '')
  );
  return new;
end;
$$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create or replace function public.sync_member_from_profile()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'approved' then
    if exists (select 1 from public.members where account = new.id) then
      if tg_op = 'UPDATE' and (new.name is distinct from old.name or new.name_ko is distinct from old.name_ko or new.position is distinct from old.position) then
        update public.members
          set name = new.name,
              name_ko = new.name_ko,
              position = case when new.position <> '' then new.position else position end
          where account = new.id;
      end if;
    else
      update public.members set account = new.id
        where id = (select id from public.members where account is null and email <> '' and lower(email) = lower(new.email) order by id limit 1);
      if not found then
        insert into public.members (name, name_ko, position, status, account)
        values (new.name, new.name_ko, case when new.position <> '' then new.position else 'Intern' end, 'Current', new.id);
      end if;
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function public.sync_member_from_profile() from public, anon, authenticated;

-- A member changes only their own name, position and public profile, never role or approval.
create or replace function public.update_my_profile(p_name text, p_name_ko text, p_position text, p_topic text, p_email text, p_photo text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_approved() then raise exception 'This account is not approved.'; end if;
  if coalesce(trim(p_name), '') = '' or coalesce(trim(p_name_ko), '') = '' then raise exception 'Both names are required.'; end if;
  if p_position = 'Professor' and not public.is_admin() then raise exception 'This position cannot be chosen.'; end if;
  if length(coalesce(p_photo, '')) > 400000 then raise exception 'The photo is too large.'; end if;
  update public.profiles set name = trim(p_name), name_ko = trim(p_name_ko), position = coalesce(p_position, position) where id = auth.uid();
  update public.members set topic = coalesce(p_topic, ''), email = coalesce(p_email, ''), photo = coalesce(p_photo, '') where account = auth.uid();
end;
$$;
revoke execute on function public.update_my_profile(text, text, text, text, text, text) from public, anon;
grant execute on function public.update_my_profile(text, text, text, text, text, text) to authenticated;

-- 14. Notices on the Home page: written by administrators ----------------------
create table if not exists public.notices (
  id bigint generated always as identity primary key,
  title text not null,
  body text not null default '',
  is_public boolean not null default false,
  pinned boolean not null default false,
  author uuid default auth.uid() references public.profiles (id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.notices enable row level security;
grant select on public.notices to anon, authenticated;
grant insert, update, delete on public.notices to authenticated;

-- visitors see only notices marked public; approved members see all
drop policy if exists notices_select on public.notices;
create policy notices_select on public.notices for select to anon, authenticated
  using (is_public or public.is_approved());
drop policy if exists notices_insert on public.notices;
create policy notices_insert on public.notices for insert to authenticated
  with check (public.is_admin());
drop policy if exists notices_update on public.notices;
create policy notices_update on public.notices for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists notices_delete on public.notices;
create policy notices_delete on public.notices for delete to authenticated
  using (public.is_admin());

grant execute on function public.is_approved() to anon;

alter table public.notices add column if not exists image text not null default '';
alter table public.notices add column if not exists has_image boolean generated always as (image <> '') stored;

-- 15. Supply request report emailed twice a month ------------------------------
create extension if not exists pg_cron;
create extension if not exists pg_net;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
create table if not exists private.app_secrets (
  key text primary key,
  value text not null
);
insert into private.app_secrets (key, value)
values ('cron_token', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
on conflict (key) do nothing;

-- The scheduled job passes a token that only the database knows. Without it nothing is returned.
create or replace function public.supply_report_data(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from private.app_secrets where key = 'cron_token' and value = p_token) then
    raise exception 'not allowed';
  end if;
  return jsonb_build_object(
    'recipients', coalesce((select jsonb_agg(email) from public.profiles where role = 'admin' and status = 'approved'), '[]'::jsonb),
    'rows', coalesce((
      select jsonb_agg(to_jsonb(t) order by t.created_at)
      from (
        select s.category, s.item, s.spec, s.unit_price, s.quantity, s.link, s.vendor, s.ordered, s.received,
               coalesce(nullif(p.name_ko, ''), p.name, '') as requester,
               to_char(s.created_at at time zone 'Asia/Seoul', 'YYYY-MM-DD') as requested_on,
               s.created_at
        from public.supplies s left join public.profiles p on p.id = s.requester
      ) t), '[]'::jsonb)
  );
end;
$$;
revoke execute on function public.supply_report_data(text) from public;
grant execute on function public.supply_report_data(text) to anon, authenticated;

-- 09:00 Korea time on the 1st and 16th of each month
select cron.unschedule(jobid) from cron.job where jobname = 'supply-report';
select cron.schedule(
  'supply-report',
  '0 0 1,16 * *',
  $job$
  select net.http_post(
    url := 'https://zwonzhskvokkqxusutpm.supabase.co/functions/v1/supply-report',
    headers := '{"Content-Type": "application/json", "apikey": "sb_publishable_1uPVcO_uG8-xpO2o3N-hxQ_zAdCJLsB"}'::jsonb,
    body := jsonb_build_object('token', (select value from private.app_secrets where key = 'cron_token')),
    timeout_milliseconds := 30000
  );
  $job$
);

-- 16. Comments on news and notices ---------------------------------------------
create table if not exists public.comments (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('news', 'notice')),
  target_id bigint not null,
  body text not null check (length(trim(body)) > 0 and length(body) <= 2000),
  author uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  author_name text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists comments_target on public.comments (kind, target_id, created_at);
alter table public.comments enable row level security;
grant select on public.comments to anon, authenticated;
grant insert, delete on public.comments to authenticated;

-- A comment is readable wherever its post is readable.
drop policy if exists comments_select on public.comments;
create policy comments_select on public.comments for select to anon, authenticated
  using (
    kind = 'news'
    or public.is_approved()
    or exists (select 1 from public.notices n where n.id = target_id and n.is_public)
  );
drop policy if exists comments_insert on public.comments;
create policy comments_insert on public.comments for insert to authenticated
  with check (public.is_approved() and author = auth.uid());
drop policy if exists comments_delete on public.comments;
create policy comments_delete on public.comments for delete to authenticated
  using (public.is_admin() or author = auth.uid());

create or replace function public.remove_comments_of_post()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.comments where kind = tg_argv[0] and target_id = old.id;
  return old;
end;
$$;
revoke execute on function public.remove_comments_of_post() from public, anon, authenticated;
drop trigger if exists news_remove_comments on public.news;
create trigger news_remove_comments after delete on public.news
  for each row execute function public.remove_comments_of_post('news');
drop trigger if exists notices_remove_comments on public.notices;
create trigger notices_remove_comments after delete on public.notices
  for each row execute function public.remove_comments_of_post('notice');

-- 17. Replies, images on comments, and likes -----------------------------------
alter table public.comments add column if not exists parent_id bigint references public.comments (id) on delete cascade;
alter table public.comments add column if not exists image text not null default '';
alter table public.comments add column if not exists has_image boolean generated always as (image <> '') stored;
alter table public.comments drop constraint if exists comments_body_check;
alter table public.comments drop constraint if exists comments_body_or_image;
alter table public.comments add constraint comments_body_or_image
  check (length(body) <= 2000 and length(image) <= 600000 and (length(trim(body)) > 0 or image <> ''));

create table if not exists public.likes (
  kind text not null check (kind in ('news', 'notice', 'comment')),
  target_id bigint not null,
  user_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (kind, target_id, user_id)
);
alter table public.likes enable row level security;
grant select, insert, delete on public.likes to authenticated;

drop policy if exists likes_select on public.likes;
create policy likes_select on public.likes for select to authenticated
  using (user_id = auth.uid());
drop policy if exists likes_insert on public.likes;
create policy likes_insert on public.likes for insert to authenticated
  with check (public.is_approved() and user_id = auth.uid());
drop policy if exists likes_delete on public.likes;
create policy likes_delete on public.likes for delete to authenticated
  using (user_id = auth.uid());

-- Totals only: how many approved members there are and how many likes each post or comment has.
create or replace function public.like_summary()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'members', (select count(*) from public.profiles where status = 'approved'),
    'counts', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'target_id', target_id, 'n', n))
                        from (select kind, target_id, count(*) as n from public.likes group by kind, target_id) t), '[]'::jsonb)
  );
$$;
revoke execute on function public.like_summary() from public;
grant execute on function public.like_summary() to anon, authenticated;

create or replace function public.remove_comments_of_post()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.comments where kind = tg_argv[0] and target_id = old.id;
  delete from public.likes where kind = tg_argv[0] and target_id = old.id;
  return old;
end;
$$;
revoke execute on function public.remove_comments_of_post() from public, anon, authenticated;

create or replace function public.remove_likes_of_comment()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.likes where kind = 'comment' and target_id = old.id;
  return old;
end;
$$;
revoke execute on function public.remove_likes_of_comment() from public, anon, authenticated;
drop trigger if exists comments_remove_likes on public.comments;
create trigger comments_remove_likes after delete on public.comments
  for each row execute function public.remove_likes_of_comment();

-- 18. News is ordered by the day the event happened ----------------------------
alter table public.news add column if not exists event_date date;
update public.news set event_date = (created_at at time zone 'Asia/Seoul')::date where event_date is null;
alter table public.news alter column event_date set default ((now() at time zone 'Asia/Seoul')::date);
alter table public.news alter column event_date set not null;

-- 19. News: several photos per post ---------------------------------------------
alter table public.news add column if not exists image_paths text[] not null default '{}';
update public.news set image_paths = array[image_path] where image_path <> '' and image_paths = '{}';

-- 20. News: the writer is anonymous, only admins see who wrote a post -----------
revoke select on public.news from anon, authenticated;
grant select (id, title, body, image_path, image_paths, event_date, created_at) on public.news to anon, authenticated;

create or replace function public.news_private()
returns table (id bigint, author_name text, mine boolean)
language sql stable security definer set search_path = public as $$
  select n.id, case when public.is_admin() then n.author_name else '' end, n.author = auth.uid()
  from public.news n
  where public.is_admin() or n.author = auth.uid();
$$;
revoke all on function public.news_private() from public, anon;
grant execute on function public.news_private() to authenticated;

-- photo paths no longer carry the writer's account id
drop policy if exists news_photo_insert on storage.objects;
create policy news_photo_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'news' and public.is_approved());
drop policy if exists news_photo_delete on storage.objects;
create policy news_photo_delete on storage.objects for delete to authenticated
  using (bucket_id = 'news' and (public.is_admin() or owner_id = auth.uid()::text or (storage.foldername(name))[1] = auth.uid()::text));

-- 21. Reactions are ordinary reply comments holding one emoji, so no extra table is needed.
drop function if exists public.reaction_summary();
drop table if exists public.reactions;

-- 22. Protocols: code protocols and server guides, approved members only -------
-- The documents themselves live only in the database, never in this repository.
create table if not exists public.protocols (
  id bigint generated always as identity primary key,
  category text not null,
  title text not null,
  body text not null default '',
  sort int not null default 0,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
alter table public.protocols enable row level security;
revoke all on public.protocols from anon;
grant select, insert, update, delete on public.protocols to authenticated;
drop policy if exists protocols_select on public.protocols;
create policy protocols_select on public.protocols for select to authenticated using (public.is_approved());
drop policy if exists protocols_insert on public.protocols;
create policy protocols_insert on public.protocols for insert to authenticated with check (public.is_admin());
drop policy if exists protocols_update on public.protocols;
create policy protocols_update on public.protocols for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists protocols_delete on public.protocols;
create policy protocols_delete on public.protocols for delete to authenticated using (public.is_admin());

-- 23. Notifications: replies to my comments and comments on my posts -----------
alter table public.profiles add column if not exists notif_seen_at timestamptz not null default now();
create or replace function public.mark_notifications_seen()
returns timestamptz language sql security definer set search_path = public as $$
  update public.profiles set notif_seen_at = now() where id = auth.uid() returning notif_seen_at;
$$;
revoke all on function public.mark_notifications_seen() from public, anon;
grant execute on function public.mark_notifications_seen() to authenticated;

create or replace function public.my_post_ids()
returns table (kind text, id bigint)
language sql stable security definer set search_path = public as $$
  select 'news', n.id from public.news n where n.author = auth.uid()
  union all
  select 'notice', t.id from public.notices t where t.author = auth.uid();
$$;
revoke all on function public.my_post_ids() from public, anon;
grant execute on function public.my_post_ids() to authenticated;

-- 24. Protocols can be kept closed: members then see the title only -------------
alter table public.protocols add column if not exists is_open boolean not null default false;
drop policy if exists protocols_select on public.protocols;
create policy protocols_select on public.protocols for select to authenticated
  using (public.is_admin() or (public.is_approved() and is_open));

create or replace function public.protocol_index()
returns table (id bigint, category text, title text, sort int, is_open boolean)
language sql stable security definer set search_path = public as $$
  select p.id, p.category, p.title, p.sort, p.is_open from public.protocols p where public.is_approved();
$$;
revoke all on function public.protocol_index() from public, anon;
grant execute on function public.protocol_index() to authenticated;

-- 25. Member order, graduation and account deletion ----------------------------
alter table public.members add column if not exists sort int not null default 0;

create or replace function public.set_member_order(p_ids bigint[])
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only administrators can do this.'; end if;
  update public.members m set sort = t.ord * 10
  from unnest(p_ids) with ordinality as t(id, ord) where m.id = t.id;
end;
$$;
revoke all on function public.set_member_order(bigint[]) from public, anon;
grant execute on function public.set_member_order(bigint[]) to authenticated;

-- graduated members keep their login, lose member-only access, and may comment on news only
alter table public.profiles drop constraint if exists profiles_status_check;
alter table public.profiles add constraint profiles_status_check check (status in ('pending', 'approved', 'rejected', 'alumni'));

create or replace function public.is_alumni()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and status = 'alumni');
$$;
revoke all on function public.is_alumni() from public;
grant execute on function public.is_alumni() to anon, authenticated;

drop policy if exists comments_insert on public.comments;
create policy comments_insert on public.comments for insert to authenticated
  with check ((public.is_approved() or (public.is_alumni() and kind = 'news')) and author = auth.uid());

create or replace function public.sync_member_from_profile()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'approved' then
    if exists (select 1 from public.members where account = new.id) then
      if tg_op = 'UPDATE' and (new.name is distinct from old.name or new.name_ko is distinct from old.name_ko or new.position is distinct from old.position) then
        update public.members
          set name = new.name,
              name_ko = new.name_ko,
              position = case when new.position <> '' then new.position else position end
          where account = new.id;
      end if;
      if tg_op = 'UPDATE' and old.status = 'alumni' then
        update public.members set status = 'Current' where account = new.id;
      end if;
    else
      update public.members set account = new.id
        where id = (select id from public.members where account is null and email <> '' and lower(email) = lower(new.email) order by id limit 1);
      if not found then
        insert into public.members (name, name_ko, position, status, account, sort)
        values (new.name, new.name_ko, case when new.position <> '' then new.position else 'Intern' end, 'Current', new.id,
                (select coalesce(max(sort), 0) + 10 from public.members));
      end if;
    end if;
  elsif new.status = 'alumni' then
    update public.members
      set status = 'Alumni', name = new.name, name_ko = new.name_ko,
          position = case when new.position <> '' then new.position else position end
      where account = new.id;
  end if;
  return new;
end;
$$;

-- deleting an account keeps what the person wrote and requested
alter table public.comments alter column author drop not null;
alter table public.comments drop constraint if exists comments_author_fkey;
alter table public.comments add constraint comments_author_fkey foreign key (author) references public.profiles (id) on delete set null;
alter table public.news alter column author drop not null;
alter table public.news drop constraint if exists news_author_fkey;
alter table public.news add constraint news_author_fkey foreign key (author) references public.profiles (id) on delete set null;
alter table public.supplies alter column requester drop not null;
alter table public.supplies drop constraint if exists supplies_requester_fkey;
alter table public.supplies add constraint supplies_requester_fkey foreign key (requester) references public.profiles (id) on delete set null;

create or replace function public.admin_delete_account(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only administrators can do this.'; end if;
  if p_id = auth.uid() then raise exception 'You cannot delete your own account.'; end if;
  delete from public.members where account = p_id and status = 'Current';
  delete from auth.users where id = p_id;
end;
$$;
revoke all on function public.admin_delete_account(uuid) from public, anon;
grant execute on function public.admin_delete_account(uuid) to authenticated;

-- 26. Supply requests carry a capture of the shop's option and price box --------
alter table public.supplies add column if not exists shot text not null default '';
alter table public.supplies add column if not exists has_shot boolean generated always as (shot <> '') stored;
alter table public.supplies drop constraint if exists supplies_shot_size;
alter table public.supplies add constraint supplies_shot_size check (length(shot) <= 1500000);

create or replace function public.supply_report_data(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from private.app_secrets where key = 'cron_token' and value = p_token) then
    raise exception 'not allowed';
  end if;
  return jsonb_build_object(
    'recipients', coalesce((select jsonb_agg(email) from public.profiles where role = 'admin' and status = 'approved'), '[]'::jsonb),
    'rows', coalesce((
      select jsonb_agg(to_jsonb(t) order by t.created_at)
      from (
        select s.id, s.category, s.item, s.spec, s.unit_price, s.quantity, s.link, s.vendor, s.ordered, s.received,
               coalesce(nullif(p.name_ko, ''), p.name, '') as requester,
               to_char(s.created_at at time zone 'Asia/Seoul', 'YYYY-MM-DD') as requested_on,
               s.created_at, s.has_shot,
               case when not s.ordered then s.shot else '' end as shot
        from public.supplies s left join public.profiles p on p.id = s.requester
      ) t), '[]'::jsonb)
  );
end;
$$;

-- 27. Supply requests become ordered when the purchase mail goes out, unless rejected
alter table public.supplies add column if not exists rejected boolean not null default false;
alter table public.supplies add column if not exists ordered_at timestamptz;

create or replace function public.supplies_track_order()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.rejected and not old.rejected then new.ordered := false; new.received := false; end if;
  if new.ordered and not old.ordered then new.rejected := false; new.ordered_at := now(); end if;
  if not new.ordered then new.ordered_at := null; end if;
  return new;
end;
$$;
drop trigger if exists supplies_track_order on public.supplies;
create trigger supplies_track_order before update on public.supplies for each row execute function public.supplies_track_order();

-- supply_report_data now leaves rejected requests out (see the live function for the full body)
create or replace function public.supply_mark_ordered(p_token text, p_ids bigint[])
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not exists (select 1 from private.app_secrets where key = 'cron_token' and value = p_token) then
    raise exception 'not allowed';
  end if;
  update public.supplies set ordered = true where id = any(p_ids) and not ordered and not rejected;
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function public.supply_mark_ordered(text, bigint[]) from public;
grant execute on function public.supply_mark_ordered(text, bigint[]) to anon, authenticated;


-- 28. Videos in posts. One short, re-encoded video per news post or notice, kept in the news bucket under v/.
alter table public.news add column if not exists video_path text not null default '';
alter table public.notices add column if not exists video_path text not null default '';
grant select (video_path) on public.news to anon, authenticated;
update storage.buckets set file_size_limit = 20971520 where id = 'news';

-- 29. Last day (Korea time) of a notice's pin. After that day the site stops pinning it and showing it in the Home popup.
alter table public.notices add column if not exists pinned_until date;

-- 30. For administrators only: who liked each post or comment, and how much storage is used.
create or replace function public.like_people()
returns table (kind text, target_id bigint, name text) language sql stable security definer set search_path = public as $$
  select l.kind, l.target_id, coalesce(nullif(p.name_ko, ''), p.name)
  from public.likes l join public.profiles p on p.id = l.user_id
  where public.is_admin() order by l.created_at;
$$;
revoke execute on function public.like_people() from public, anon;
grant execute on function public.like_people() to authenticated;

create or replace function public.storage_usage()
returns jsonb language sql stable security definer set search_path = public as $$
  select case when public.is_admin() then jsonb_build_object(
    'database', pg_database_size(current_database()),
    'files', (select coalesce(sum((o.metadata->>'size')::bigint), 0) from storage.objects o)
  ) end;
$$;
revoke execute on function public.storage_usage() from public, anon;
grant execute on function public.storage_usage() to authenticated;

-- 31. Second lock on the private tables: only the database owner, which row level security does not limit, uses them.
alter table private.app_secrets enable row level security;
