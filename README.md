# The CON

*Where dating is a little unconventional.*

A dating app for the geek community: gamers, cosplayers, tabletop players, anime fans and superfans. People match on shared fandoms and break the ice by playing a game together.

**Status:** Invite-only beta. Themed badges with photo galleries, matching, trivia duels, safety tools, live messaging, and invite codes.

## Tech

- [Next.js](https://nextjs.org) 15 (App Router, TypeScript)
- [Supabase](https://supabase.com) for login and the database
- [Vercel](https://vercel.com) for hosting
- Plain CSS in `app/globals.css` (the comic-convention look lives there)

## Go live (no coding needed)

1. **Supabase:** create a project. Open **Project Settings > API** and keep the tab open. You'll need the Project URL and the `anon` public key.
2. **Vercel:** choose **Add New > Project** and import this GitHub repo.
3. Before deploying, open **Environment Variables** and add:
   - `NEXT_PUBLIC_SUPABASE_URL`: your Project URL
   - `NEXT_PUBLIC_SUPABASE_ANON_KEY`: your anon public key
4. Click **Deploy**. You'll get a link like `thecon.vercel.app`.
5. **Back in Supabase:** go to **Authentication > URL Configuration**. Set **Site URL** to your Vercel link, and add `https://YOUR-SITE.vercel.app/auth/callback` under **Redirect URLs**.
6. Still in Supabase, open **Authentication > Emails > Confirm signup**. Replace `{{ .ConfirmationURL }}` with `{{ .SiteURL }}/auth/callback?token_hash={{ .TokenHash }}&type=email` so the email link works on any device or browser.
7. **Set up the profile tables (Phase 2):** in Supabase, open **SQL Editor > New query**, paste everything from `supabase/phase2_profiles.sql`, and click **Run**. This creates the tables, the fandom list, the photo storage and the security rules. It's safe to run again.
8. **Set up matching (Phase 3):** run `supabase/phase3_matching.sql` the same way.
9. **Set up icebreakers (Phase 4):** run `supabase/phase4_icebreakers.sql` the same way.
10. **Set up safety tools (Phase 5):** run `supabase/phase5_safety.sql`. Then make yourself a moderator:
    `insert into admins (user_id) select id from auth.users where email = 'you@example.com' on conflict do nothing;`
    A **Moderation** link then appears in your menu.
11. **Set up messaging (Phase 6):** run `supabase/phase6_messaging.sql`.
12. **Turn on the invite-only beta (Phase 7):** run `supabase/phase7_invites.sql`. From then on, sign-up needs a code. Create codes on the **Moderation** page (each has a share link). Use the switch there to open sign-up to everyone later.
13. **Set up the new games (Phase 8):** run `supabase/phase8_games.sql`.
14. **Security tidy-up (Phase 9):** run `supabase/phase9_security.sql`. The database then refuses anyone under 18, keeps photo files hidden from blocked people, and stops anyone asking whether two other people have blocked each other.
15. **Contact email:** in Vercel, add `NEXT_PUBLIC_CONTACT_EMAIL` (your support inbox) under Environment Variables, then redeploy.
16. Visit your site, get a badge, and click the link in the confirmation email.

Every push to `main` redeploys automatically.

Never commit `.env.local` or paste keys into code or chat. Only the `anon` key belongs in the app. The `service_role` key must never go in this project.

## Run it on your computer (optional)

```bash
npm install
cp .env.example .env.local   # then fill in the two values
npm run dev                  # opens at http://localhost:3000
```

For local testing, also add `http://localhost:3000/auth/callback` to Supabase's Redirect URLs.

## Where things live

| Path | What it is |
| --- | --- |
| `app/page.tsx` | Landing page |
| `app/signup`, `app/login` | Sign-up (18+ check, code of conduct) and log-in |
| `app/home` | Sends you to your badge, or to make one if you're new |
| `app/profile` | Your badge page, plus `edit/` for the profile editor |
| `components/Badge.tsx` | The themed convention badge |
| `components/FandomPicker.tsx` | Category, fandom and fan-level dropdowns |
| `components/PhotoManager.tsx` | Photo upload and removal |
| `lib/themes.ts` | Badge theme list and fan levels |
| `app/discover` | Discover feed (one profile at a time) plus like/pass/block/report actions |
| `app/matches`, `app/people/[id]` | Your matches and a match's full profile |
| `components/ProfileView.tsx` | Badge + About layout used on every profile page |
| `components/SafetyMenu.tsx` | Block and report menu |
| `app/duel/[id]`, `components/Countdown.tsx` | Timed duels (Trivia and Well, Technically…): play, wait, results, rematch |
| `app/this-or-that`, `components/ThisOrThat.tsx` | This or That quick picks |
| `app/games/actions.ts` | Two Truths & a Lie: save and guess |
| `app/chat/[id]`, `components/ChatThread.tsx` | Live chat with a match |
| `app/admin` | Moderation page (moderators only): invite codes, plus the report queue with notes, status, suspend and verify |
| `components/InviteManager.tsx` | Create, share and switch off invite codes; invite-only on/off |
| `components/PhotoManager.tsx` | Upload (resized in the browser, location data removed), choose badge photo, remove |
| `app/conduct`, `app/safety`, `app/privacy`, `app/terms` | Code of Conduct, safety tips, privacy policy and terms (the last two are drafts) |
| `lib/site.ts` | Contact email and policy date |
| `supabase/*.sql` | Database scripts to run in the Supabase SQL Editor |
| `app/auth/actions.ts` | Sign-up, log-in and log-out logic |
| `app/auth/callback` | Where the confirmation email link lands |
| `lib/supabase/` | Supabase connection helpers |
| `middleware.ts` | Keeps sessions fresh and guards `/home` |
| `app/globals.css` | Colors, fonts and the comic-convention style |

## Adding fandoms or badge themes

- **New fandom:** in the Supabase SQL Editor, run
  `insert into fandoms (name, category, sort) values ('Your Fandom', 'TV & Film', 99);`
  Use an existing category name, or a new one to create a new dropdown group.
- **New badge theme:** add it to `lib/themes.ts`, add a `.theme-<id>` block in `app/globals.css`, and add the id to the `badge_theme` check in the database.

## Adding game content

**Trivia question.** Run this in the Supabase SQL Editor (answer_index counts from 0, so 0 = the first choice). Answers are shuffled for every player automatically.

```sql
insert into trivia_questions (fandom_id, question, choices, answer_index)
values ((select id from fandoms where name = 'Doctor Who'),
        'Your question here?', array['Choice A', 'Choice B', 'Choice C', 'Choice D'], 1);
```

Use `null` instead of the `select` for a general geek question.

**Well, Technically… statement.** Split the statement into four parts, in reading order, and say which part is wrong:

```sql
insert into trivia_questions (fandom_id, question, choices, answer_index, kind, explanation)
values ((select id from fandoms where name = 'Star Wars'),
        'Darth Vader tells Luke "I am your father" on Cloud City, right before Luke loses his left hand.',
        array['Darth Vader tells Luke', '"I am your father"', 'on Cloud City', 'right before Luke loses his left hand'],
        3, 'technically', 'Well, technically… Luke loses his right hand.');
```

**This or That pair:** `insert into tot_items (a, b) values ('Cats', 'Dogs');`

The more questions there are, the harder it is to memorize answers. Each new duel picks questions neither player has seen before.

## Roadmap

1. ~~Setup: login and deploy~~
2. ~~Profiles: fandom picker, badge themes, about-me fields, photos~~
3. ~~Matching: shared-fandom score, Discover feed, matches, block/report~~
4. ~~Icebreakers: fandom trivia duel, Roll20 and Board Game Arena links, likes sent~~
5. ~~Safety: moderation queue, suspensions, verified badges, account deletion, Code of Conduct, safety tips, privacy and terms drafts~~
6. ~~Messaging: live chat, unread badges, duel results posted to the chat~~
7. ~~Invite-only beta and photo galleries~~
8. ~~More games: timed and shuffled trivia (200 questions), Well, Technically… (44 statements), Two Truths & a Lie, This or That (40 pairs)~~
9. Next: ID + selfie age verification through a provider (e.g. Stripe Identity, Persona, Veriff, Yoti) that sets the verified flag. Never store ID images ourselves. Have a lawyer review the privacy policy and terms before launch.
