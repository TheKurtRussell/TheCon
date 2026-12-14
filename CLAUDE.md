# The CON: notes for AI coding sessions

"The CON: Where dating is a little unconventional" is a dating web app for the geek community (cosplayers, gamers, tabletop players, anime fans, superfans). People match on shared fandoms, then break the ice by playing a short game together.

The owner is a beginner vibe coder. Explain changes in plain language, keep code simple, build one small piece at a time, and say exactly how to test it.

## Stack
- Next.js 15 App Router + TypeScript, React 19
- Supabase (`@supabase/ssr`) for login, Postgres and storage. Turn on Row Level Security for every table.
- Vercel hosting; pushes to `main` deploy
- Plain CSS in `app/globals.css`, with tokens as CSS variables. No Tailwind.

## Look
Comic-book convention style: thick `--ink` outlines, hard offset shadows, halftone `.dots`, Bangers display font, Inter body.
Palette: ink #121212, paper #FFF6E5, red #D7263D, yellow #FFC914, blue #1B4DFF.
Don't copy Comic-Con's or any other real convention's logo or branding.

## Database changes
Put each change in a new `supabase/phaseN_*.sql` that's safe to re-run. The owner pastes it into the Supabase SQL Editor.

## Rules that matter
- 18+ only. Keep birthdate private and show age only.
- Never commit secrets. Use `.env.local` and Vercel env vars. Never use the `service_role` key in the app.
- Identity fields (pronouns, gender) are free text with suggestions, never forced binary choices.
- Block must hide people both ways everywhere. Reports go to a moderation queue.
- Show location as city only.

## Phases
1. Setup (done): auth, landing page, protected /home
2. Profiles (done): supabase/phase2_profiles.sql. profiles (public fields + badge_theme), profile_private (birthdate, owner-only; others get age via profile_age()), fandoms (seeded, by category), profile_fandoms (level 1-3), photos (private 'photos' bucket, folder = user id, signed URLs). Badge themes are in lib/themes.ts plus `.theme-<id>` in globals.css plus the DB check constraint. Keep all three in sync. Themes use colors and patterns only, never logos or characters.
3. Matching (done): supabase/phase3_matching.sql. Private prefs on profile_private: appear_in (groups a person opts into: women/men/nonbinary), show_me (incl. 'everyone'), age_min/age_max (default 18-99). Visibility is mutual: both sides' choices must allow it. discover_profiles() score = sum of the lower fan level per shared fandom, plus 1 per category both have. record_swipe() returns true on a match; my_matches(); is_match(). Only matches can open /people/[id]. blocks hide people both ways via is_blocked_pair() in the profiles/photos/profile_fandoms select policies. reports table feeds the Phase 5 mod queue. Age is always shown on badges.
4. Icebreakers (done): supabase/phase4_icebreakers.sql. trivia_questions (124 seeded, fandom_id null = general; no grants, so members can't read answers), duels (5 question_ids, active/done) + duel_answers, all through definer functions: start_duel(other) (matches only; reuses the active duel; questions from shared fandoms, topped up with general), get_duel(did) (reveals an answer only after you answer it, or once the duel is done), answer_question(did, qidx, pick) (in order), duel_with(other), my_likes_sent(). Turn-based, so players play on their own time. Roll20 and Board Game Arena are external links.
5. Safety (done): supabase/phase5_safety.sql. admins table plus is_admin(); /admin queue uses the admin_* definer functions (reports, update status/note, suspend, verify). suspensions are folded into is_blocked_pair(), so a suspended account is hidden everywhere; middleware sends suspended users to /suspended via am_i_suspended(). verifications table (verified flag only; badge shows "✓ VERIFIED"). delete_my_account() deletes auth.users and everything cascades; the app removes photo files first. Policy pages: /conduct, /safety, /privacy and /terms (the last two are marked as drafts). Contact email comes from NEXT_PUBLIC_CONTACT_EMAIL (lib/site.ts).
6. Messaging (done): supabase/phase6_messaging.sql. messages (sender, recipient, body up to 2000 characters, kind text/system, read_at). Select RLS covers your own threads, minus blocked or suspended people. send_message() (matches only, 30 per minute), mark_read(other), unread_counts(). A trigger on duels posts a system message with the result. The table is in the supabase_realtime publication; ChatThread subscribes to INSERTs and also polls every 8s as a backup. Text only, no images.
7. Invites + photos (done): supabase/phase7_invites.sql. app_settings.invite_only (on by default); invite_codes (CON-XXXXXX, max_uses, expiry, active) plus invite_redemptions. An AFTER INSERT trigger on auth.users (invite_gate) needs raw_user_meta_data.invite_code while invite-only is on, so the database enforces it. invite_code_ok() and signup_needs_invite() are callable by anon for the sign-up page. /signup?invite=CODE prefills the code. Moderators manage codes in InviteManager on /admin. Photos: loadProfileView returns photoUrls (up to 6), and ProfileView shows a gallery. PhotoManager resizes to 1600px JPEG in the browser (which strips EXIF/GPS), allows multi-upload, and has "Use on badge" (position 0). The first save redirects to /profile/edit?welcome=1#photos.
8. Games (done): supabase/phase8_games.sql. trivia_questions.kind is trivia or technically (technically: the choices are 4 statement parts in reading order, plus an explanation). duels.kind matches. Answers are shuffled per player via seeded_order(duel+player+idx). duel_time_limit() is 20s: open_question(did) starts the clock (duel_question_starts), and answer_question rejects answers later than 20+5s (pick -1 = timeout; stored with choice null and timed_out). start_duel(other, game) prefers unseen questions and the fandoms you share. duel_with(other, game). Two Truths: ttl_sets/ttl_guesses with set_my_ttl, my_ttl, ttl_for (shuffled per guesser), and guess_ttl (one guess per version; posts a system chat message). This or That: tot_items/tot_answers with tot_next, tot_answer, tot_progress, and tot_compare(other) (matches only). The games hub is on /people/[id]. The Two Truths editor is on /profile/edit#ttl. /this-or-that.
9. Security (done): supabase/phase9_security.sql. A trigger on profile_private (check_adult_birthdate) refuses birthdates under 18 or before 1900, so 18+ no longer relies on the sign-up form alone (user_metadata can be edited by the user). is_blocked_pair(a, b) returns true unless auth.uid() is a or b. Always pass the signed-in person as one side. The storage select policy on 'photos' also checks is_blocked_pair against the folder's user id. seeded_order and duel_time_limit have a fixed search_path. TRUNCATE/TRIGGER/REFERENCES are revoked from anon and authenticated.
10. Next: ID verification provider writing to verifications (method 'provider'); lawyer review of /privacy and /terms; custom domain.
