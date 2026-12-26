#!/bin/sh
# Moves songs marked with the Remove button in Home Assistant to /music/Deleted, nothing is erased.
# Marks are ratings: 1 star = Christine's dashboard (only her music), 2 stars = Mobile dashboard (everyone's music).
set -eu
umask 007
DB=$ND_DATAFOLDER/navidrome.db
MUSIC=${MUSIC:-/music}
q() { sqlite3 -bail -cmd ".timeout 20000" "$@"; }

# Stop if a Navidrome update changed the tables used here
ok=$(q -readonly "$DB" "select
  (select count(*) from pragma_table_info('annotation') where name in ('user_id','item_id','item_type','rating','rated_at'))
  + (select count(*) from pragma_table_info('media_file') where name in ('id','path','library_id','missing'))
  + (select count(*) from pragma_table_info('library') where name in ('id','path'))")
[ "$ok" = 11 ] || { echo "Unknown database layout ($ok/11), nothing moved"; exit 1; }

FROM="from annotation a join media_file m on m.id = a.item_id join library l on l.id = m.library_id
  where a.item_type = 'media_file' and a.rating in (1, 2) and m.missing = 0"
ids=$(q -readonly "$DB" "select distinct m.id $FROM")
n=$(printf '%s' "$ids" | grep -c . || true)
[ "$n" -le 50 ] || { echo "$n songs marked, more than 50 looks wrong, nothing moved"; exit 1; }

moved=0
for id in $ids; do
  case $id in *[!A-Za-z0-9]*) echo "Skipped odd id"; continue ;; esac
  root=$(q -readonly "$DB" "select l.path $FROM and m.id = '$id' limit 1")
  path=$(q -readonly "$DB" "select m.path $FROM and m.id = '$id' limit 1")
  rating=$(q -readonly "$DB" "select min(a.rating) $FROM and m.id = '$id'")
  case $rating in 1) owner=Christine ;; *) owner=${root##*/} ;; esac
  src=$root/$path
  dst=$MUSIC/Deleted/$owner/$path
  if [ "$root" != "$MUSIC/$owner" ]; then
    echo "Not from ${owner}'s music, kept: $src"
  elif [ ! -f "$src" ] || [ -L "$src" ]; then
    echo "File not found, kept the mark: $src"
    continue
  else
    [ ! -e "$dst" ] || dst="${dst%.*} ($(date +%Y%m%d-%H%M%S)).${dst##*.}"
    mkdir -p "$(dirname "$dst")"
    mv -n "$src" "$dst"
    { [ ! -e "$src" ] && [ -f "$dst" ]; } || { echo "Move failed: $src"; exit 1; }
    echo "Moved: $src -> $dst"
    moved=$((moved + 1))
  fi
  # Clear the mark, so a song that is put back stays
  q "$DB" "update annotation set rating = 0, rated_at = null where item_type = 'media_file' and item_id = '$id'"
done
echo "Done: $moved moved, $n marked"
