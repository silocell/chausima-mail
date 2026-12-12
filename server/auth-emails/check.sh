#!/usr/bin/env bash
# Why doesn't the security phrase show in the account emails? Read-only: is the sign-in service using our email
# designs, can it fetch them, do the designs have the phrase in them, and has this person saved a phrase (yes/no
# only - the phrase itself is never shown). Changes nothing.
#   Run:  sudo bash check.sh you@example.com
SB=/home/opc/supabase; WHO="${1:-}"
echo "== email designs the sign-in service is set to use"
docker exec supabase-auth env 2>/dev/null | grep -E '^GOTRUE_MAILER_(TEMPLATES|SUBJECTS)_RECOVERY' | sed 's/^/   /'
[ "$(docker exec supabase-auth env 2>/dev/null | grep -c '^GOTRUE_MAILER_TEMPLATES_')" = 0 ] && echo "   NONE - run the auth-emails install command first"
echo; echo "== can it fetch the reset design, and is the phrase in it?"
u=$(docker exec supabase-auth printenv GOTRUE_MAILER_TEMPLATES_RECOVERY 2>/dev/null)
if [ -n "$u" ]; then
  body=$(curl -s -m 10 "$u"); echo "   from this server: $(printf %s "$body" | wc -c) bytes, phrase part in it: $(printf %s "$body" | grep -c 'chz_phrase')"
  docker exec supabase-auth sh -c "wget -q -O - '$u' 2>/dev/null | grep -c chz_phrase || echo 0" 2>/dev/null | sed 's/^/   from inside the sign-in service: phrase part lines = /'
fi
echo; echo "== sign-in service started at (it reads the designs again after a restart)"
docker inspect -f '   {{.State.StartedAt}}' supabase-auth
if [ -n "$WHO" ]; then
  echo; echo "== has $WHO saved a security phrase? (yes/no only)"
  docker exec -i supabase-db psql -U postgres -tA -v who="$WHO" <<'SQL' | sed 's/^/   /'
select case when count(*)=0 then 'no account with that address'
            when bool_or(coalesce(raw_user_meta_data->>'chz_phrase','') <> '') then 'yes, a phrase is saved'
            else 'no phrase saved on this account' end
from auth.users where lower(email)=lower(:'who');
SQL
fi
echo; echo "== how many accounts have saved a security phrase (number only)"
docker exec -i supabase-db psql -U postgres -tA -c "select count(*) from auth.users where coalesce(raw_user_meta_data->>'chz_phrase','') <> ''" 2>/dev/null | sed 's/^/   /'
echo; echo "== recent email errors from the sign-in service"
docker logs supabase-auth --since 2h 2>&1 | grep -iE 'template|mail|smtp' | grep -iE 'error|fail|warn' | tail -5 | cut -c1-220 | sed -E 's/[A-Za-z0-9._%+-]+@/•••@/g; s/^/   /'
echo; echo "done (nothing was changed)"
