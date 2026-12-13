-- IGU Youth Hub 2.0. Run once in a NEW Supabase project (SQL Editor).
-- No sample participant records. Registration remains closed until an administrator opens it.
begin;
create table if not exists public.igu_settings (
 id integer primary key check(id=1), team_open boolean not null default false, camp_open boolean not null default false,
 team_limit integer not null default 8 check(team_limit between 8 and 10), player_limit integer not null default 96 check(player_limit between 80 and 96),
 min_roster integer not null default 8 check(min_roster between 5 and 12), max_roster integer not null default 12 check(max_roster between 5 and 12),
 event_date date not null default '2027-01-01', announcement text not null default '', check(min_roster<=max_roster)
);
insert into public.igu_settings(id) values(1) on conflict do nothing;
create table if not exists public.igu_teams(
 id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(),
 name text not null, university text not null, captain text not null, phone text not null, players text[] not null,
 color text not null default '', consent boolean not null check(consent),
 status text not null default 'pending' check(status in ('pending','confirmed','waiting','incomplete','withdrawn')),
 check(cardinality(players) between 5 and 12)
);
create unique index if not exists igu_team_name_unique on public.igu_teams(lower(btrim(name)));
create table if not exists public.igu_camp(
 id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(), name text not null, university text not null,
 study text not null default '', phone text not null, interest text not null check(interest in ('yes','interested','undecided')),
 activities text[] not null default '{}', notes text not null default '', consent boolean not null check(consent),
 status text not null default 'pending' check(status in ('pending','confirmed','waiting','withdrawn'))
);
create unique index if not exists igu_camp_phone_unique on public.igu_camp(phone);
create table if not exists public.igu_matches(
 code text primary key, phase text not null, seq integer not null unique, start_at time not null, end_at time not null,
 team_a uuid references public.igu_teams(id), team_b uuid references public.igu_teams(id),
 source_a text references public.igu_matches(code), source_b text references public.igu_matches(code),
 score_a integer, score_b integer, pen_a integer, pen_b integer, winner uuid references public.igu_teams(id),
 check(team_a is not null or source_a is not null), check(team_b is not null or source_b is not null)
);
create table if not exists public.igu_audit(id bigint generated always as identity primary key, created_at timestamptz not null default now(), actor text not null, action text not null, target text not null default '');
create table if not exists public.igu_activities(id uuid primary key default gen_random_uuid(), title text not null, category text not null, description text not null, event_date date, published boolean not null default false, created_at timestamptz not null default now());
insert into public.igu_activities(title,category,description) select x.title,x.category,x.description from (values
('من الفكرة إلى التجسيد','ريادة الأعمال','برنامج تطبيقي مقترح من دراسة الفكرة إلى بناء نموذج أولي وعرض المشروع.'),
('الباحث الشاب','علمي','ورشات في منهجية البحث وإعداد المشاريع العلمية.'),
('فلسطين ذاكرة وهوية','ثقافي','لقاءات ثقافية ومعارض للتراث الفلسطيني.'),
('التأهيل المهني','مهني','ورشات السيرة الذاتية ومقابلات العمل والفرص الدراسية.')) as x(title,category,description) where not exists(select 1 from public.igu_activities a where a.title=x.title);
-- Access is server-side only. No anonymous or authenticated table grants.
alter table public.igu_settings enable row level security;
alter table public.igu_teams enable row level security;
alter table public.igu_camp enable row level security;
alter table public.igu_matches enable row level security;
alter table public.igu_audit enable row level security;
alter table public.igu_activities enable row level security;
revoke all on public.igu_settings,public.igu_teams,public.igu_camp,public.igu_matches,public.igu_audit,public.igu_activities from public,anon,authenticated;
grant all on public.igu_settings,public.igu_teams,public.igu_camp,public.igu_matches,public.igu_audit,public.igu_activities to service_role;
grant usage,select on sequence public.igu_audit_id_seq to service_role;
create or replace function public.igu_public() returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('settings',(select to_jsonb(s)-'id' from public.igu_settings s where id=1),
 'confirmed',(select count(*) from public.igu_teams where status='confirmed'),
 'matches',coalesce((select jsonb_agg(jsonb_build_object('code',m.code,'phase',m.phase,'seq',m.seq,'start_at',m.start_at,'end_at',m.end_at,'a',coalesce(a.name,'فائز '||m.source_a),'b',coalesce(b.name,'فائز '||m.source_b),'ready',(m.team_a is not null and m.team_b is not null),'score_a',m.score_a,'score_b',m.score_b,'pen_a',m.pen_a,'pen_b',m.pen_b,'winner',w.name) order by m.seq) from public.igu_matches m left join public.igu_teams a on a.id=m.team_a left join public.igu_teams b on b.id=m.team_b left join public.igu_teams w on w.id=m.winner),'[]'::jsonb),
 'activities',coalesce((select jsonb_agg(jsonb_build_object('title',title,'category',category,'description',description,'event_date',event_date) order by event_date nulls last,created_at) from public.igu_activities where published),'[]'::jsonb));
$$;
create or replace function public.igu_admin_data() returns jsonb language sql stable set search_path='' as $$
 select public.igu_public() || jsonb_build_object('teams',coalesce((select jsonb_agg(to_jsonb(t) order by created_at desc) from public.igu_teams t),'[]'::jsonb),'camp',coalesce((select jsonb_agg(to_jsonb(c) order by created_at desc) from public.igu_camp c),'[]'::jsonb),'all_activities',coalesce((select jsonb_agg(to_jsonb(a) order by created_at desc) from public.igu_activities a),'[]'::jsonb),'audit',coalesce((select jsonb_agg(to_jsonb(x) order by id desc) from (select * from public.igu_audit order by id desc limit 80)x),'[]'::jsonb));
$$;
create or replace function public.igu_submit_team(p jsonb) returns jsonb language plpgsql set search_path='' as $$
declare s public.igu_settings%rowtype; roster text[]; tid uuid;
begin
 select * into s from public.igu_settings where id=1 for update;
 if not s.team_open or exists(select 1 from public.igu_matches) then raise exception 'registration_closed'; end if;
 select array_agg(btrim(v)) into roster from jsonb_array_elements_text(p->'players') v;
 if roster is null or cardinality(roster) not between s.min_roster and s.max_roster or exists(select 1 from unnest(roster) v where length(v) not between 2 and 100) or (select count(distinct lower(v)) from unnest(roster) v)<>cardinality(roster) then raise exception 'invalid_roster'; end if;
 if length(btrim(coalesce(p->>'name',''))) not between 2 and 80 or length(btrim(coalesce(p->>'university',''))) not between 2 and 100 or length(btrim(coalesce(p->>'captain',''))) not between 2 and 100 or coalesce(p->>'phone','') !~ '^\+?[0-9]{7,15}$' or p->>'consent' is distinct from 'true' or p->>'captainConsent' is distinct from 'true' or length(coalesce(p->>'color',''))>50 then raise exception 'invalid_data'; end if;
 if (select count(*) from public.igu_teams where created_at>now()-interval '10 minutes')>=40 or (select count(*) from public.igu_teams)>=500 then raise exception 'try_later'; end if;
 insert into public.igu_teams(name,university,captain,phone,players,color,consent) values(btrim(p->>'name'),btrim(p->>'university'),btrim(p->>'captain'),p->>'phone',roster,coalesce(p->>'color',''),true) returning id into tid;
 return jsonb_build_object('reference',upper(substr(tid::text,1,8)));
end;$$;
create or replace function public.igu_submit_camp(p jsonb) returns jsonb language plpgsql set search_path='' as $$
declare cid uuid; arr text[];
begin
 perform 1 from public.igu_settings where id=1 and camp_open for update;
 if not found then raise exception 'registration_closed'; end if;
 if length(btrim(coalesce(p->>'name',''))) not between 2 and 100 or length(btrim(coalesce(p->>'university',''))) not between 2 and 100 or coalesce(p->>'phone','') !~ '^\+?[0-9]{7,15}$' or p->>'consent' is distinct from 'true' or coalesce(p->>'interest','') not in ('yes','interested','undecided') or length(coalesce(p->>'notes',''))>500 or length(coalesce(p->>'study',''))>120 then raise exception 'invalid_data'; end if;
 select coalesce(array_agg(v),'{}') into arr from jsonb_array_elements_text(coalesce(p->'activities','[]'::jsonb)) v;
 if cardinality(arr)>5 or exists(select 1 from unnest(arr) v where v not in ('رياضة','ثقافة','ورشات','رحلات','تطوع')) then raise exception 'invalid_data'; end if;
 if (select count(*) from public.igu_camp where created_at>now()-interval '10 minutes')>=80 or (select count(*) from public.igu_camp)>=2000 then raise exception 'try_later'; end if;
 insert into public.igu_camp(name,university,study,phone,interest,activities,notes,consent) values(btrim(p->>'name'),btrim(p->>'university'),coalesce(p->>'study',''),p->>'phone',p->>'interest',arr,coalesce(p->>'notes',''),true) returning id into cid;
 return jsonb_build_object('reference',upper(substr(cid::text,1,8)));
end;$$;
create or replace function public.igu_change_status(p jsonb, actor_name text) returns jsonb language plpgsql set search_path='' as $$
declare s public.igu_settings%rowtype; t public.igu_teams%rowtype; new_status text:=p->>'status'; target_id uuid:=(p->>'id')::uuid; kind text:=p->>'kind';
begin
 select * into s from public.igu_settings where id=1 for update;
 if kind='team' then
  if new_status not in ('pending','confirmed','waiting','incomplete','withdrawn') or new_status is null then raise exception 'invalid_data'; end if;
  if exists(select 1 from public.igu_matches) then raise exception 'draw_locked'; end if;
  select * into t from public.igu_teams where id=target_id for update;
  if not found then raise exception 'not_found'; end if;
  if new_status='confirmed' then
   if cardinality(t.players) not between s.min_roster and s.max_roster then raise exception 'invalid_roster'; end if;
   if (select count(*) from public.igu_teams where status='confirmed' and id<>target_id)>=s.team_limit or (select coalesce(sum(cardinality(players)),0) from public.igu_teams where status='confirmed' and id<>target_id)+cardinality(t.players)>s.player_limit then raise exception 'capacity'; end if;
   if exists(select 1 from public.igu_teams q cross join lateral unnest(q.players) qp cross join lateral unnest(t.players) tp where q.status='confirmed' and q.id<>target_id and lower(btrim(qp))=lower(btrim(tp))) then raise exception 'duplicate_player'; end if;
  end if;
  update public.igu_teams set status=new_status where id=target_id;
 elsif kind='camp' then
  if new_status not in ('pending','confirmed','waiting','withdrawn') or new_status is null then raise exception 'invalid_data'; end if;
  update public.igu_camp set status=new_status where id=target_id;
  if not found then raise exception 'not_found'; end if;
 else raise exception 'invalid_data'; end if;
 insert into public.igu_audit(actor,action,target) values(actor_name,kind||':'||new_status,target_id::text);
 return jsonb_build_object('ok',true);
end;$$;
create or replace function public.igu_update_settings(p jsonb, actor_name text) returns jsonb language plpgsql set search_path='' as $$
declare s public.igu_settings%rowtype; tl int; pl int; mn int; mx int; op boolean; dt date;
begin
 select * into s from public.igu_settings where id=1 for update;
 tl:=coalesce((p->>'team_limit')::int,s.team_limit); pl:=coalesce((p->>'player_limit')::int,s.player_limit); mn:=coalesce((p->>'min_roster')::int,s.min_roster); mx:=coalesce((p->>'max_roster')::int,s.max_roster); op:=coalesce((p->>'team_open')::boolean,s.team_open); dt:=coalesce((p->>'event_date')::date,s.event_date);
 if tl not between 8 and 10 or pl not between 80 and 96 or mn not between 5 and 12 or mx not between mn and 12 or length(coalesce(p->>'announcement',''))>600 then raise exception 'invalid_data'; end if;
 if exists(select 1 from public.igu_matches) and (op or tl<>s.team_limit or pl<>s.player_limit or mn<>s.min_roster or mx<>s.max_roster or dt<>s.event_date) then raise exception 'draw_locked'; end if;
 if (select count(*) from public.igu_teams where status='confirmed')>tl or (select coalesce(sum(cardinality(players)),0) from public.igu_teams where status='confirmed')>pl or exists(select 1 from public.igu_teams where status='confirmed' and cardinality(players) not between mn and mx) then raise exception 'capacity'; end if;
 update public.igu_settings set team_limit=tl,player_limit=pl,min_roster=mn,max_roster=mx,team_open=op,camp_open=coalesce((p->>'camp_open')::boolean,s.camp_open),event_date=dt,announcement=coalesce(p->>'announcement',s.announcement) where id=1;
 insert into public.igu_audit(actor,action) values(actor_name,'settings'); return jsonb_build_object('ok',true);
end;$$;
create or replace function public.igu_draw(actor_name text) returns jsonb language plpgsql set search_path='' as $$
declare a uuid[]; n int; qtime time[]; stime time[]; seqno int:=0; s public.igu_settings%rowtype;
begin
 select * into s from public.igu_settings where id=1 for update;
 if s.team_open then raise exception 'close_first'; end if;
 if exists(select 1 from public.igu_matches) then raise exception 'draw_locked'; end if;
 select array_agg(id order by random()) into a from public.igu_teams where status='confirmed'; n:=coalesce(cardinality(a),0);
 if n not between 8 and 10 then raise exception 'draw_count'; end if;
 if n=8 then qtime:=array['19:00'::time,'19:25'::time,'19:40'::time,'19:55'::time]; stime:=array['20:25'::time,'20:40'::time];
 elsif n=9 then qtime:=array['19:25'::time,'19:40'::time,'19:55'::time,'20:10'::time]; stime:=array['20:40'::time,'20:55'::time];
  insert into public.igu_matches(code,phase,seq,start_at,end_at,team_a,team_b) values('P1','تمهيدي',1,'19:00','19:15',a[8],a[9]); seqno:=1;
 else qtime:=array['19:40'::time,'19:55'::time,'20:10'::time,'20:25'::time]; stime:=array['20:45'::time,'21:00'::time];
  insert into public.igu_matches(code,phase,seq,start_at,end_at,team_a,team_b) values('P1','تمهيدي',1,'19:00','19:15',a[7],a[8]),('P2','تمهيدي',2,'19:25','19:40',a[9],a[10]); seqno:=2;
 end if;
 insert into public.igu_matches(code,phase,seq,start_at,end_at,team_a,team_b,source_b) values
 ('Q1','ربع النهائي',seqno+1,qtime[1],qtime[1]+interval '15 min',a[1],a[2],null),
 ('Q2','ربع النهائي',seqno+2,qtime[2],qtime[2]+interval '15 min',a[3],case when n=10 then null else a[4] end,case when n=10 then 'P1' end),
 ('Q3','ربع النهائي',seqno+3,qtime[3],qtime[3]+interval '15 min',case when n=10 then a[4] else a[5] end,case when n=10 then a[5] else a[6] end,null),
 ('Q4','ربع النهائي',seqno+4,qtime[4],qtime[4]+interval '15 min',case when n=10 then a[6] else a[7] end,case when n=8 then a[8] else null end,case when n=9 then 'P1' when n=10 then 'P2' end);
 insert into public.igu_matches(code,phase,seq,start_at,end_at,source_a,source_b) values('S1','نصف النهائي',seqno+5,stime[1],stime[1]+interval '15 min','Q1','Q2'),('S2','نصف النهائي',seqno+6,stime[2],stime[2]+interval '15 min','Q3','Q4');
 insert into public.igu_matches(code,phase,seq,start_at,end_at,source_a,source_b) values('F','النهائي',seqno+7,'21:30','21:45','S1','S2');
 insert into public.igu_audit(actor,action,target) values(actor_name,'draw',n::text); return jsonb_build_object('ok',true,'matches',n-1);
end;$$;
create or replace function public.igu_result(p jsonb, actor_name text) returns jsonb language plpgsql set search_path='' as $$
declare m public.igu_matches%rowtype; a int:=(p->>'score_a')::int; b int:=(p->>'score_b')::int; pa int:=(p->>'pen_a')::int; pb int:=(p->>'pen_b')::int; w uuid;
begin
 perform 1 from public.igu_settings where id=1 for update;
 select * into m from public.igu_matches where code=p->>'code' for update;
 if not found or m.team_a is null or m.team_b is null then raise exception 'not_ready'; end if;
 if exists(select 1 from public.igu_matches where (source_a=m.code or source_b=m.code) and winner is not null) then raise exception 'result_locked'; end if;
 if a is null or b is null or a not between 0 and 99 or b not between 0 and 99 then raise exception 'invalid_score'; end if;
 if a=b then if pa is null or pb is null or pa not between 0 and 99 or pb not between 0 and 99 or pa=pb then raise exception 'invalid_penalties'; end if; else pa:=null;pb:=null; end if;
 w:=case when a>b or (a=b and pa>pb) then m.team_a else m.team_b end;
 update public.igu_matches set score_a=a,score_b=b,pen_a=pa,pen_b=pb,winner=w where code=m.code;
 update public.igu_matches set team_a=w where source_a=m.code;
 update public.igu_matches set team_b=w where source_b=m.code;
 insert into public.igu_audit(actor,action,target) values(actor_name,'result',m.code); return jsonb_build_object('ok',true);
end;$$;
create or replace function public.igu_activity(p jsonb, actor_name text) returns jsonb language plpgsql set search_path='' as $$
declare aid uuid; title_text text:=btrim(coalesce(p->>'title','')); category_text text:=btrim(coalesce(p->>'category','')); descr text:=btrim(coalesce(p->>'description',''));
begin
 if length(title_text) not between 2 and 100 or length(category_text) not between 2 and 40 or length(descr) not between 2 and 600 then raise exception 'invalid_data'; end if;
 if coalesce(p->>'id','')='' then insert into public.igu_activities(title,category,description,event_date,published) values(title_text,category_text,descr,nullif(p->>'event_date','')::date,coalesce((p->>'published')::boolean,false)) returning id into aid;
 else aid:=(p->>'id')::uuid; update public.igu_activities set title=title_text,category=category_text,description=descr,event_date=nullif(p->>'event_date','')::date,published=coalesce((p->>'published')::boolean,false) where id=aid; if not found then raise exception 'not_found'; end if; end if;
 insert into public.igu_audit(actor,action,target) values(actor_name,'activity',aid::text); return jsonb_build_object('ok',true);
end;$$;
-- Restrict every RPC to the backend role, including read-only calls.
revoke execute on function public.igu_public(),public.igu_admin_data(),public.igu_submit_team(jsonb),public.igu_submit_camp(jsonb),public.igu_change_status(jsonb,text),public.igu_update_settings(jsonb,text),public.igu_draw(text),public.igu_result(jsonb,text),public.igu_activity(jsonb,text) from public,anon,authenticated;
grant execute on function public.igu_public(),public.igu_admin_data(),public.igu_submit_team(jsonb),public.igu_submit_camp(jsonb),public.igu_change_status(jsonb,text),public.igu_update_settings(jsonb,text),public.igu_draw(text),public.igu_result(jsonb,text),public.igu_activity(jsonb,text) to service_role;
notify pgrst,'reload schema';
commit;