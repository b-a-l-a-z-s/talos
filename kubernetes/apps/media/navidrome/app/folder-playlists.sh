#!/bin/sh
# Keeps one self-updating playlist per top-level music folder in Navidrome.
# Known folders are remembered, so a playlist deleted by hand stays deleted.
set -eu
DB=$ND_DATAFOLDER/navidrome.db
KNOWN=$ND_DATAFOLDER/folder-playlists.known
W=$(mktemp -d)
cd "$W"
q() { sqlite3 -bail -cmd ".timeout 20000" "$@"; }

# Stop if a Navidrome update changed the tables used here
ok=$(q -readonly "$DB" "select
  (select count(*) from pragma_table_info('playlist') where name in ('id','name','comment','path','rules','song_count'))
  + (select count(*) from pragma_table_info('media_file') where name in ('path','library_id','missing'))
  + (select count(*) from pragma_table_info('library') where name in ('id','name','path'))
  + (select count(*) from pragma_table_info('playlist_tracks') where name = 'playlist_id')
  + (select count(*) from pragma_table_info('playlist_fields') where name = 'playlist_id')")
[ "$ok" = 14 ] || { echo "Unknown database layout ($ok/14), nothing changed"; exit 1; }

[ -f "$KNOWN" ] && cp "$KNOWN" known.csv || : > known.csv

# folders: current ones; have: folder playlists; todo: new folders; gone: playlists without a folder
q work.db <<SQL
.mode csv
create table known (lib integer, dir text);
.import known.csv known
attach 'file:$DB?mode=ro' as n;
create table folders as select distinct library_id lib, substr(path, 1, instr(path, '/') - 1) dir
  from n.media_file where missing = 0 and instr(path, '/') > 0;
create table have as select id, json_extract(rules, '\$.all[0].is.library_id') lib,
  rtrim(json_extract(rules, '\$.all[1].startsWith.filepath'), '/') dir
  from n.playlist where comment like 'Folder playlist%' and json_valid(rules)
  and json_extract(rules, '\$.all[1].startsWith.filepath') is not null;
create table todo as select row_number() over (order by f.lib, f.dir) i, f.lib, f.dir, l.path root,
  case f.lib when 1 then '' else l.name || ' - ' end || f.dir name,
  'Folder playlist' || case f.lib when 1 then '' else ' (' || l.name || ')' end comment
  from folders f join n.library l on l.id = f.lib
  where not exists (select 1 from have h where h.lib = f.lib and h.dir = f.dir)
  and not exists (select 1 from known k where k.lib = f.lib and k.dir = f.dir);
create table gone as select h.id, h.dir from have h
  where not exists (select 1 from folders f where f.lib = h.lib and f.dir = h.dir);
SQL
new=$(q work.db "select count(*) from todo")
gone=$(q work.db "select count(*) from gone")

i=1
while [ "$i" -le "$new" ]; do
  q work.db "attach 'file:$DB?mode=ro' as n; select '#EXTM3U'; select '#PLAYLIST:' || name from todo where i = $i;
    select t.root || '/' || m.path from todo t join n.media_file m on m.library_id = t.lib and m.missing = 0
    and substr(m.path, 1, length(t.dir) + 1) = t.dir || '/' where t.i = $i order by m.path" > "$i.m3u"
  /app/navidrome pls import -n -l error "$i.m3u"
  i=$((i + 1))
done
[ "$new" = 0 ] || q "$DB" <<SQL
attach '$W/work.db' as w;
begin immediate;
update playlist set (name, comment, rules, path) = (select t.name, t.comment, json_object('all', json_array(
  json_object('is', json_object('library_id', t.lib)),
  json_object('startsWith', json_object('filepath', t.dir || '/'))), 'sort', 'filepath'), ''
  from w.todo t where '$W/' || t.i || '.m3u' = playlist.path)
  where path in (select '$W/' || i || '.m3u' from w.todo);
commit;
SQL

# Many folders gone at once means the music share is unavailable, not that they were deleted
if [ "$gone" -gt 5 ]; then
  echo "$gone folders missing at once, keeping their playlists"
elif [ "$gone" -gt 0 ]; then
  q work.db "select 'Removed: ' || dir from gone"
  q "$DB" <<SQL
attach '$W/work.db' as w;
begin immediate;
delete from playlist_tracks where playlist_id in (select id from w.gone);
delete from playlist_fields where playlist_id in (select id from w.gone);
delete from playlist where id in (select id from w.gone);
commit;
SQL
fi
[ "$gone" -gt 5 ] || { q -csv work.db "select lib, dir from folders order by 1, 2" > new.csv && cp new.csv "$KNOWN"; }
echo "Done: $new new, $gone gone, $(q work.db 'select count(*) from folders') folders"
