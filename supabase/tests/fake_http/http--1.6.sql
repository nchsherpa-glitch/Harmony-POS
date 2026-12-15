-- LOCAL TEST STAND-IN for pgsql-http: same types and function names, but no network.
-- Tests put answers in extensions.fake_http_script; every request is written to extensions.fake_http_log.
create domain @extschema@.http_method as text check (value ilike any (array['get','post','put','delete','patch','head']));
create type @extschema@.http_header as (field varchar, value varchar);
create type @extschema@.http_request as (method @extschema@.http_method, uri varchar, headers @extschema@.http_header[], content_type varchar, content varchar);
create type @extschema@.http_response as (status integer, content_type varchar, headers @extschema@.http_header[], content varchar);
create function @extschema@.http_header(field varchar, value varchar) returns @extschema@.http_header
  language sql as $$ select row($1, $2)::@extschema@.http_header $$;
create function @extschema@.http_set_curlopt(curlopt varchar, value varchar) returns boolean language sql as $$ select true $$;
create table @extschema@.fake_http_script (id serial primary key, method text, uri_like text, status int, content text, used boolean not null default false);
create table @extschema@.fake_http_log (id serial primary key, method text, uri text, auth text, content text);
create function @extschema@.http(request @extschema@.http_request) returns @extschema@.http_response language plpgsql as $$
declare r record;
begin
  insert into @extschema@.fake_http_log (method, uri, auth, content)
  values (upper(request.method), request.uri, (select h.value from unnest(request.headers) h where h.field = 'Authorization'), request.content);
  select * into r from @extschema@.fake_http_script s
  where not s.used and upper(s.method) = upper(request.method) and request.uri like s.uri_like order by s.id limit 1;
  if not found then raise exception 'fake http: no scripted answer for % %', request.method, request.uri; end if;
  update @extschema@.fake_http_script set used = true where id = r.id;
  if r.status = 0 then raise exception 'Couldn''t connect to server'; end if;
  return row(r.status, 'application/json', null, r.content)::@extschema@.http_response;
end $$;
