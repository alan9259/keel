#!/bin/sh
# Prints the SQL that makes a dev test account already confirmed, so no email is sent (Supabase's
# built-in sender has tight limits). Run the output through the Supabase connection; the account
# can then sign in with this password. Test accounts use example.com addresses.
#
#   supabase/tests/test_account.sh keel-test-api@example.com "$(openssl rand -hex 16)"
set -eu
email="$1"
password="$2"
case "$email" in
  keel-test-*@example.com) ;;
  *) echo "test accounts are keel-test-...@example.com" >&2; exit 2 ;;
esac
case "$password" in
  *"'"*) echo "the password can't contain a quote" >&2; exit 2 ;;
esac
cat <<SQL
with u as (
  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change,
    email_change_token_current, phone_change, phone_change_token, reauthentication_token,
    is_sso_user, is_anonymous
  ) values (
    '00000000-0000-0000-0000-000000000000', gen_random_uuid(), 'authenticated', 'authenticated',
    '$email', extensions.crypt('$password', extensions.gen_salt('bf')), now(),
    '{"provider":"email","providers":["email"]}', '{}', now(), now(),
    '', '', '', '', '', '', '', '',
    false, false
  ) returning id, email
)
insert into auth.identities (id, provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
select gen_random_uuid(), u.id::text, u.id,
       jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true, 'phone_verified', false),
       'email', now(), now(), now()
from u
returning user_id, identity_data->>'email' as email;
SQL
