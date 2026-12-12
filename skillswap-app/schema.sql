-- SkillSwap database. Run once in Supabase: SQL Editor > New query > paste > Run.

create extension if not exists pgcrypto;

-- ---------- tables ----------
create table allowed_domains (domain text primary key);
insert into allowed_domains values ('edu'), ('ac.in'), ('edu.in');   -- add more college domains here

create table approved_spaces (name text primary key);
insert into approved_spaces values ('Central Library'), ('Student Union Lounge'), ('Campus Cafeteria');

create table profiles (
  id uuid primary key references auth.users on delete cascade,
  name text not null check (length(name) between 1 and 80),
  college text not null check (length(college) between 1 and 120),
  credits int not null default 3 check (credits >= 0),
  rating_avg numeric(3,2) not null default 0,
  rating_count int not null default 0,
  created_at timestamptz not null default now()
);

create table skills (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  skill text not null check (length(skill) between 1 and 60),
  kind text not null check (kind in ('teach', 'learn')),
  level text check (level in ('Beginner', 'Intermediate', 'Advanced')),
  rate int not null default 0 check (rate between 0 and 10000),
  ai_score int, ai_topics jsonb, ai_feedback text
);
create unique index skills_unique on skills (user_id, kind, lower(skill));

create table sessions (
  id uuid primary key default gen_random_uuid(),
  learner_id uuid not null references profiles(id),
  teacher_id uuid not null references profiles(id),
  skill text not null,
  pay text not null check (pay in ('credit', 'swap', 'money')),
  price int not null default 0,
  offer text,
  scheduled_at timestamptz not null,
  mode text not null check (mode in ('online', 'offline')),
  space text,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'completed', 'cancelled', 'declined')),
  learner_ok boolean not null default false,
  teacher_ok boolean not null default false,
  rated boolean not null default false,
  created_at timestamptz not null default now(),
  check (learner_id <> teacher_id)
);

create table ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references profiles(id) on delete cascade,
  session_id uuid references sessions(id),
  description text not null,
  credits int not null default 0,
  money int not null default 0,
  created_at timestamptz not null default now()
);

create table ratings (
  session_id uuid primary key references sessions(id),
  teacher_id uuid not null references profiles(id),
  stars int not null check (stars between 1 and 5)
);

create table blocks (
  blocker_id uuid references profiles(id) on delete cascade,
  blocked_id uuid references profiles(id) on delete cascade,
  primary key (blocker_id, blocked_id)
);

create table reports (
  id bigint generated always as identity primary key,
  reporter_id uuid references profiles(id) on delete set null,
  reported_id uuid references profiles(id) on delete set null,
  reason text not null check (length(reason) <= 500),
  created_at timestamptz not null default now()
);

-- ---------- helpers ----------
create function is_blocked(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from blocks
    where (blocker_id = a and blocked_id = b) or (blocker_id = b and blocked_id = a))
$$;

-- Only college emails can sign up; creates the profile and the welcome credits.
create function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare d text := lower(split_part(new.email, '@', 2));
begin
  if not exists (select 1 from allowed_domains a where d = a.domain or d like '%.' || a.domain) then
    raise exception 'Please sign up with your college email address';
  end if;
  insert into profiles (id, name, college) values (
    new.id,
    left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''), 'Student'), 80),
    left(coalesce(nullif(trim(new.raw_user_meta_data->>'college'), ''), 'Unknown college'), 120));
  insert into ledger (user_id, description, credits) values (new.id, 'Welcome bonus', 3);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

-- ---------- row level security ----------
alter table allowed_domains enable row level security;
alter table approved_spaces enable row level security;
alter table profiles enable row level security;
alter table skills enable row level security;
alter table sessions enable row level security;
alter table ledger enable row level security;
alter table ratings enable row level security;
alter table blocks enable row level security;
alter table reports enable row level security;

revoke all on allowed_domains, approved_spaces, profiles, skills, sessions, ledger, ratings, blocks, reports from anon, authenticated;
grant select on profiles, skills, sessions, ledger, blocks, approved_spaces to authenticated;
grant update (name, college) on profiles to authenticated;       -- credits and ratings can never be edited directly
grant insert (user_id, skill, kind, level, rate) on skills to authenticated;
grant update (level, rate) on skills to authenticated;           -- AI scores can only be set by the server
grant delete on skills to authenticated;
grant delete on blocks to authenticated;

create policy profiles_read on profiles for select to authenticated
  using (id = auth.uid() or not is_blocked(auth.uid(), id));
create policy profiles_update on profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());
create policy skills_read on skills for select to authenticated
  using (user_id = auth.uid() or not is_blocked(auth.uid(), user_id));
create policy skills_insert on skills for insert to authenticated with check (user_id = auth.uid());
create policy skills_update on skills for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy skills_delete on skills for delete to authenticated using (user_id = auth.uid());
create policy sessions_read on sessions for select to authenticated using (auth.uid() in (learner_id, teacher_id));
create policy ledger_read on ledger for select to authenticated using (user_id = auth.uid());
create policy blocks_read on blocks for select to authenticated using (blocker_id = auth.uid());
create policy blocks_delete on blocks for delete to authenticated using (blocker_id = auth.uid());
create policy spaces_read on approved_spaces for select to authenticated using (true);

-- ---------- actions (the only way to change sessions, credits and ratings) ----------
create function request_session(p_teacher uuid, p_skill text, p_pay text, p_offer text,
  p_when timestamptz, p_mode text, p_space text) returns uuid
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t skills; sid uuid; price int := 0;
begin
  if me is null then raise exception 'Please log in'; end if;
  if me = p_teacher then raise exception 'You cannot book yourself'; end if;
  if is_blocked(me, p_teacher) then raise exception 'This student is not available'; end if;
  select * into t from skills where user_id = p_teacher and kind = 'teach' and lower(skill) = lower(p_skill);
  if not found then raise exception 'This student does not teach that skill'; end if;
  if p_pay = 'credit' and (select credits from profiles where id = me) < 1 then
    raise exception 'You need at least 1 credit'; end if;
  if p_pay = 'money' then
    if t.rate <= 0 then raise exception 'This teacher does not charge for sessions'; end if;
    price := t.rate;
  end if;
  if p_pay = 'swap' and coalesce(trim(p_offer), '') = '' then
    raise exception 'Say which skill you will teach in return'; end if;
  if p_when < now() then raise exception 'Pick a time in the future'; end if;
  if p_mode = 'offline' and not exists (select 1 from approved_spaces where name = p_space) then
    raise exception 'Choose an approved campus space'; end if;
  insert into sessions (learner_id, teacher_id, skill, pay, price, offer, scheduled_at, mode, space)
  values (me, p_teacher, t.skill, p_pay, price, left(p_offer, 60), p_when, p_mode, p_space)
  returning id into sid;
  return sid;
end $$;

create function respond_session(p_id uuid, p_action text) returns void
language plpgsql security definer set search_path = public as $$
declare s sessions;
begin
  select * into s from sessions where id = p_id for update;
  if not found or auth.uid() not in (s.learner_id, s.teacher_id) then raise exception 'Session not found'; end if;
  if p_action = 'accept' and auth.uid() = s.teacher_id and s.status = 'pending' then
    update sessions set status = 'accepted' where id = p_id;
  elsif p_action = 'decline' and auth.uid() = s.teacher_id and s.status = 'pending' then
    update sessions set status = 'declined' where id = p_id;
  elsif p_action = 'cancel' and s.status in ('pending', 'accepted') then
    update sessions set status = 'cancelled' where id = p_id;
  else raise exception 'That is not allowed right now'; end if;
end $$;

-- Both people confirm; credits move only after both have confirmed, and not before the session starts.
create function confirm_session(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s sessions;
begin
  select * into s from sessions where id = p_id for update;
  if not found or auth.uid() not in (s.learner_id, s.teacher_id) then raise exception 'Session not found'; end if;
  if s.status <> 'accepted' then raise exception 'This session is not scheduled'; end if;
  if now() < s.scheduled_at - interval '15 minutes' then raise exception 'You can confirm once the session has started'; end if;
  if auth.uid() = s.learner_id then update sessions set learner_ok = true where id = p_id; s.learner_ok := true;
  else update sessions set teacher_ok = true where id = p_id; s.teacher_ok := true; end if;
  if s.learner_ok and s.teacher_ok then
    if s.pay = 'credit' then
      update profiles set credits = credits - 1 where id = s.learner_id and credits >= 1;
      if not found then raise exception 'The learner has no credits left'; end if;
      update profiles set credits = credits + 1 where id = s.teacher_id;
      insert into ledger (user_id, session_id, description, credits) values
        (s.learner_id, p_id, 'Learned ' || s.skill, -1), (s.teacher_id, p_id, 'Taught ' || s.skill, 1);
    elsif s.pay = 'money' then
      insert into ledger (user_id, session_id, description, money) values
        (s.learner_id, p_id, 'Paid for ' || s.skill, -s.price), (s.teacher_id, p_id, 'Earned from ' || s.skill, s.price);
    else
      insert into ledger (user_id, session_id, description) values
        (s.learner_id, p_id, 'Skill swap: ' || s.skill), (s.teacher_id, p_id, 'Skill swap: ' || coalesce(s.offer, s.skill));
    end if;
    update sessions set status = 'completed' where id = p_id;
  end if;
end $$;

create function rate_session(p_id uuid, p_stars int) returns void
language plpgsql security definer set search_path = public as $$
declare s sessions;
begin
  select * into s from sessions where id = p_id for update;
  if not found or s.learner_id <> auth.uid() or s.status <> 'completed' or s.rated then
    raise exception 'You cannot rate this session'; end if;
  insert into ratings (session_id, teacher_id, stars) values (p_id, s.teacher_id, p_stars);
  update sessions set rated = true where id = p_id;
  update profiles set rating_avg = round((rating_avg * rating_count + p_stars) / (rating_count + 1), 2),
    rating_count = rating_count + 1 where id = s.teacher_id;
end $$;

create function block_user(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_id = auth.uid() then raise exception 'You cannot block yourself'; end if;
  insert into blocks values (auth.uid(), p_id) on conflict do nothing;
  update sessions set status = 'cancelled' where status in ('pending', 'accepted')
    and ((learner_id = auth.uid() and teacher_id = p_id) or (teacher_id = auth.uid() and learner_id = p_id));
end $$;

create function report_user(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into reports (reporter_id, reported_id, reason) values (auth.uid(), p_id, left(p_reason, 500));
end $$;

revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
