#!/usr/bin/env bash
# Two tills use the same gift card at the same moment: the second must wait for the first and then see what is left,
# so a card can never be spent twice. Runs on the database run.sh just built (uses the gift shop from 95_giftcards.sql).
set -euo pipefail
db() { psql -q -X -At -v ON_ERROR_STOP=1 -d harmony_test "$@"; }
as_till="set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';"
# A 50 kr card (paid), and two 65 kr orders.
card=$(db -c "$as_till select t.sell_card(5000);" | tail -1)
o1=$(db -c "$as_till select t.order('g_burger');" | tail -1)
o2=$(db -c "$as_till select t.order('g_burger');" | tail -1)
# Till 1 takes the card and holds its transaction open for 3 seconds; till 2 tries the same card meanwhile.
db -c "begin; $as_till select public.pay_giftcard(t.gtok(), '$o1', '$card')->>'used_ore'; select pg_sleep(3); commit;" > /tmp/race1.out &
sleep 1
r2=$(db -c "$as_till select coalesce(j->>'reason', 'used ' || (j->>'used_ore')) from (select public.pay_giftcard(t.gtok(), '$o2', '$card') j) x;" | tail -1)
wait
r1=$(grep -E '^[0-9]+$' /tmp/race1.out | head -1 || true)
if [ "$r1" != "5000" ] || [ "$r2" != "empty" ]; then echo "FAIL race: till 1 used '$r1', till 2 got '$r2' (expected 5000 and empty)"; exit 1; fi
spent=$(db -c "select -sum(m.amount_ore) from public.gift_card_moves m where m.kind = 'redeem' and m.sale_id in ('$o1', '$o2')")
if [ "$spent" != "5000" ]; then echo "FAIL race: the card paid $spent øre in total"; exit 1; fi
echo "PASS supabase/tests/race_giftcard.sh"
