import Link from "next/link";
import SiteHeader from "@/components/SiteHeader";
import { signUp } from "@/app/auth/actions";
import { createClient } from "@/lib/supabase/server";
import { supabaseEnv } from "@/lib/supabase/env";

export default async function SignupPage({
  searchParams,
}: {
  searchParams: Promise<{ error?: string; sent?: string; invite?: string }>;
}) {
  const { error, sent, invite } = await searchParams;

  // Is the invite-only beta switched on? (Off if the check isn't set up.)
  let needsInvite = false;
  if (supabaseEnv()) {
    const supabase = await createClient();
    const { data } = await supabase.rpc("signup_needs_invite");
    needsInvite = data === true;
  }

  return (
    <>
      <SiteHeader />
      <main className="auth dots">
        <div className="panel">
          <div className="panel-top">
            <h1>Get your badge</h1>
          </div>

          {sent ? (
            <div className="panel-body">
              <p className="alert" role="status">
                Check your email! Click the link we sent to confirm your account.
              </p>
              <p className="switch">
                Already confirmed? <Link href="/login">Log in</Link>
              </p>
            </div>
          ) : (
            <form action={signUp} className="panel-body">
              {error && (
                <p className="alert" role="alert">
                  {error}
                </p>
              )}
              {needsInvite && (
                <label className="field">
                  Invite code
                  <input
                    name="invite"
                    defaultValue={invite ?? ""}
                    placeholder="CON-XXXXXX"
                    autoCapitalize="characters"
                    autoComplete="off"
                    spellCheck={false}
                    maxLength={32}
                    required
                  />
                  <span className="hint" style={{ margin: 0, fontWeight: 400 }}>
                    We&rsquo;re in an invite-only beta. Got a code from a friend? Pop it in here.
                  </span>
                </label>
              )}
              <label className="field">
                Email
                <input name="email" type="email" autoComplete="email" required />
              </label>
              <label className="field">
                Password (8+ characters)
                <input name="password" type="password" autoComplete="new-password" minLength={8} required />
              </label>
              <label className="field">
                Birthdate (you must be 18+)
                <input name="birthdate" type="date" autoComplete="bday" required />
              </label>
              <label className="check">
                <input name="conduct" type="checkbox" required />
                <span>
                  I&rsquo;m 18 or older and I agree to treat everyone at The CON with respect, per the{" "}
                  <a href="/conduct" target="_blank" rel="noopener">code of conduct</a>, and I accept the{" "}
                  <a href="/terms" target="_blank" rel="noopener">terms</a> and{" "}
                  <a href="/privacy" target="_blank" rel="noopener">privacy policy</a>.
                </span>
              </label>
              <button type="submit" className="btn btn-hero">
                Join The CON
              </button>
              <p className="switch">
                Have a badge already? <Link href="/login">Log in</Link>
              </p>
            </form>
          )}
        </div>
      </main>
    </>
  );
}
