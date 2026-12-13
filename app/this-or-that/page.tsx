import Link from "next/link";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { supabaseEnv } from "@/lib/supabase/env";
import AppHeader from "@/components/AppHeader";
import ThisOrThat from "@/components/ThisOrThat";

export const dynamic = "force-dynamic";

// Answer This or That picks. Matches can then see how much you agree.
export default async function ThisOrThatPage() {
  if (!supabaseEnv()) redirect("/login");
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const [{ data: items }, { data: progress }] = await Promise.all([
    supabase.rpc("tot_next", { how_many: 10 }),
    supabase.rpc("tot_progress"),
  ]);
  const p = (progress ?? { answered: 0, total: 0 }) as { answered: number; total: number };

  return (
    <>
      <AppHeader />
      <main className="dots" style={{ padding: "40px 0 80px" }}>
        <div className="wrap duel-wrap">
          <h1 className="h2">This or That</h1>
          <p className="duel-sub">
            Quick picks, no wrong answers. Your matches see how many you agree on, and you see theirs.
          </p>
          <div className="card">
            <p className="q-meta" style={{ marginBottom: 12 }}>
              You&rsquo;ve answered {p.answered} of {p.total}
            </p>
            <ThisOrThat items={(items ?? []) as { id: number; a: string; b: string }[]} />
          </div>
          <p style={{ marginTop: 20 }}>
            <Link href="/matches">See how you compare with your matches &rarr;</Link>
          </p>
        </div>
      </main>
    </>
  );
}
