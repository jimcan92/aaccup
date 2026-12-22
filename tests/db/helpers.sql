-- Test helpers, in their own schema. Each check prints one line: PASS|name or FAIL|name|why.
-- Checks run the given SQL as the current role (security invoker) unless noted.

create schema t;
grant usage on schema t to public;

-- Stable ids by name: t.id('ie_a1')
create function t.id(p text) returns uuid language sql immutable as $$ select md5('aaccup-test:' || p)::uuid $$;

create function t.ok(p_name text, p_ok boolean, p_why text default '') returns text
language sql immutable as $$
	select case when p_ok is true then 'PASS|' || p_name else 'FAIL|' || p_name || '|' || coalesce(p_why, '') end
$$;

-- The token Supabase Auth would issue now: claims from auth.users. Pair with "set local role".
create function t.claims(p_user text) returns void
language plpgsql security definer as $$
declare v_meta jsonb;
begin
	select raw_app_meta_data into strict v_meta from auth.users where id = t.id(p_user);
	perform set_config('request.jwt.claims',
		jsonb_build_object('sub', t.id(p_user), 'role', 'authenticated', 'app_metadata', v_meta)::text, true);
end $$;

create function t.claims_anon() returns void language sql as $$
	select set_config('request.jwt.claims', '{"role":"anon"}', true)
$$;
create function t.claims_service() returns void language sql as $$
	select set_config('request.jwt.claims', '{"role":"service_role"}', true)
$$;

-- Look at the stored data past RLS and grants.
create function t.peek(p_sql text) returns text
language plpgsql security definer as $$
declare v text;
begin
	execute p_sql into v;
	return v;
end $$;

-- Runs the SQL and undoes it. Rows affected or returned, or the error.
create function t.probe(p_sql text, out n bigint, out state text, out msg text)
language plpgsql as $$
begin
	begin
		execute p_sql;
		get diagnostics n = row_count;
		raise exception using errcode = 'TT000';
	exception
		when sqlstate 'TT000' then null;
		when others then
			n := null; state := sqlstate; msg := sqlerrm;
	end;
end $$;

-- Refused = no rows, no permission, one of the app's own messages, or a constraint.
-- Any other error (a typo, a missing column) is not a refusal and fails the check.
create function t.refused(p_n bigint, p_state text) returns boolean language sql immutable as $$
	select coalesce(p_n = 0, false) or coalesce(p_state in ('42501', 'P0001', '23505', '23514'), false)
$$;

create function t.denied(p_name text, p_sql text, p_state text default null) returns text
language plpgsql as $$
declare r record;
begin
	r := t.probe(p_sql);
	return t.ok(p_name, t.refused(r.n, r.state) and (p_state is null or r.state = p_state),
		format('rows=%s error=%s %s', r.n, r.state, r.msg));
end $$;

-- Must work and touch or return exactly this many rows. Undone afterwards.
create function t.allowed(p_name text, p_sql text, p_rows bigint default 1) returns text
language plpgsql as $$
declare r record;
begin
	r := t.probe(p_sql);
	return t.ok(p_name, r.n = p_rows, format('rows=%s, expected %s, error=%s %s', r.n, p_rows, r.state, r.msg));
end $$;

-- Same, but the change stays for the rest of the transaction.
create function t.does(p_name text, p_sql text, p_rows bigint default 1) returns text
language plpgsql as $$
declare v bigint;
begin
	execute p_sql;
	get diagnostics v = row_count;
	return t.ok(p_name, v = p_rows, format('rows=%s, expected %s', v, p_rows));
exception when others then
	return t.ok(p_name, false, sqlstate || ' ' || sqlerrm);
end $$;

create function t.same(p_name text, p_got text, p_want text) returns text language sql immutable as $$
	select t.ok(p_name, p_got is not distinct from p_want, format('got %s, expected %s', p_got, p_want))
$$;

-- Attacks run on the old schema (t.mode = vulnerable: must work there, so the test is real) and
-- on the final one (t.mode = fixed: must be refused).
create function t.attack(p_name text, p_sql text) returns text
language plpgsql as $$
declare r record;
begin
	r := t.probe(p_sql);
	if current_setting('t.mode') = 'vulnerable' then
		return t.ok('works before: ' || p_name, r.n > 0, format('rows=%s error=%s %s', r.n, r.state, r.msg));
	end if;
	return t.ok('refused now: ' || p_name, t.refused(r.n, r.state), format('rows=%s error=%s %s', r.n, r.state, r.msg));
end $$;

create function t.attack_if(p_name text, p_worked boolean) returns text language sql stable as $$
	select case when current_setting('t.mode') = 'vulnerable'
		then t.ok('works before: ' || p_name, p_worked)
		else t.ok('refused now: ' || p_name, not p_worked) end
$$;
