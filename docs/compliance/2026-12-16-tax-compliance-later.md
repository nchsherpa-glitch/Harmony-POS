# Tax and government compliance: parked until the core system is built

Owner's decision (2026-12-16): build the whole system first; tax/government work (Denmark now, Nepal later) comes after.
The owner will handle MitID Erhverv (OCES3 organisationscertifikat) themselves. The design must work for both countries.

## What the core system must keep possible (so nothing has to be redone)
- Every finished sale/refund already has a permanent, gapless per-store number (`sales.chain_seq`) and a hash chain.
  Keep it: it becomes the Danish transaction number `nr`, and the signature chain hooks in at `private.finish_sale`.
- Sales are never edited or deleted; refunds are new linked entries; Z reports are frozen and numbered.
- Keep country-specific rules out of the core: tax rate, currency, time zone, receipt texts and (later) signing and export
  come from the store's settings / a per-country module, not hard-coded.

## Denmark (found in Skattestyrelsen documents, Dec 2026)
Sources: Technical description Danish SAF-T format for Cash Register data v1.5.3 (Mar 2025); Guideline for implementing
digital signature in digital cash registers v1.5.1 (Mar 2025); FAQ for leverandører (4 Jul 2025); Code list v1.2.1 (Jun 2023).
Copies are fetched from skat.dk (allowed in the "Harmony-POS" cloud environment).
- Legal basis: BEK nr 2246 af 30/11/2021 (momsbekendtgørelsen) §64.
- Signature: RSA-SHA512, 3072-bit key from the business's OCES3 organisationscertifikat (or the supplier's), PKCS#1 v1.5.
  Signed at completion of each transaction (not in batch), chained to the previous signature ("0" for the first).
  String: `previous_signature;nr;transID;transType;transDate;transTime;empID;transAmntIn;transAmntEx;registerID;companyIdent`
  (amounts with "." and 2 decimals, Danish local time hh:mm:ss, values identical to the SAF-T file).
  Stored per transaction with keyVersion; the PEM certificate goes in `certificateData`.
  Postgres cannot make RSA signatures: plan = a Supabase Edge Function holding the key (as a secret), called by the database
  through the locked `private_net` http extension when a sale is finished; a sale is refused if signing fails.
- Transaction number: unique per CVR, consecutive, never reset; must be printed on the receipt.
- SAF-T Cash Register XML (UTF-8) produced by the till itself for a requested period; name
  `SAF-T Cash Register_<CVR>_<yyyymmddhh24miss>_<n>_<of>.xml`. Contains company, employees, articles, basics (code lists
  10–13), VAT codes (standard 1 = 25 %), location/cashregister, events (13003 log in, 13008 X, 13009 Z, 13013 return receipt …),
  eventReport (Z contents incl. cash drawer openings) and signed cashtransactions (11001 cash sale, 11013 return …).
- Digital payments (card, MobilePay) must be registered automatically (done for SumUp). Online orders (Wolt, Just Eat …)
  must also be registered.
- The 6 unsigned test sales should be wiped once before going live (or the first file will hold unsigned transactions).

## Nepal
Not researched yet (VAT 13 %, NPR, Asia/Kathmandu, IRD billing rules). To do when the Nepal shop is planned.
