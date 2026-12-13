import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { supabaseEnv } from "@/lib/supabase/env";
import { loadProfileView } from "@/lib/profiles";
import AppHeader from "@/components/AppHeader";
import ProfileView from "@/components/ProfileView";
import SafetyMenu from "@/components/SafetyMenu";
import { startDuel } from "@/app/duel/actions";
import { guessTtl } from "@/app/games/actions";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type DuelState = { id: string; status: string; my_count: number; their_count: number } | null;
type Ttl = {
  ready: boolean;
  statements?: string[];
  guessed?: boolean;
  my_pick?: number | null;
  lie?: number | null;
  correct?: boolean | null;
} | null;
type Tot = { both: number; agree: number; items: { a: string; b: string; mine: number; theirs: number }[] } | null;

// Button label and note for a timed duel, depending on where it's at.
function duelState(duel: DuelState, name: string, fresh: string) {
  if (duel?.status === "active" && duel.my_count < 5) {
    return {
      label: duel.my_count === 0 ? "Your turn: play" : "Continue",
      note: `${name} has answered ${duel.their_count} of 5.`,
    };
  }
  if (duel?.status === "active") return { label: "View game", note: `You're done. Waiting on ${name} (${duel.their_count}/5).` };
  if (duel?.status === "done") return { label: "See results", note: "Open the results and hit Rematch for a new round." };
  return { label: "Start a game", note: fresh };
}

// A match's full badge, profile and games.
export default async function PersonPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ error?: string }>;
}) {
  if (!supabaseEnv()) redirect("/login");
  const { id } = await params;
  const { error } = await searchParams;
  if (!UUID.test(id)) notFound();

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");
  if (id === user.id) redirect("/profile");

  // Only matches can open a full profile page.
  const { data: matched } = await supabase.rpc("is_match", { other: id });
  if (!matched) notFound();

  const data = await loadProfileView(supabase, id);
  if (!data) notFound();
  const name = data.profile.display_name ?? "them";

  const [{ data: trivia }, { data: technically }, { data: ttlData }, { data: totData }] = await Promise.all([
    supabase.rpc("duel_with", { other: id, game: "trivia" }),
    supabase.rpc("duel_with", { other: id, game: "technically" }),
    supabase.rpc("ttl_for", { target: id }),
    supabase.rpc("tot_compare", { other: id }),
  ]);
  const triviaState = duelState(
    trivia as DuelState,
    name,
    "Five timed questions from the fandoms you share. Loser picks the first-date snack."
  );
  const techState = duelState(
    technically as DuelState,
    name,
    "Five geeky statements, each with one wrong detail. Spot it before the timer runs out."
  );
  const ttl = ttlData as Ttl;
  const tot = totData as Tot;
  const disagreements = tot?.items.filter((i) => i.mine !== i.theirs).slice(0, 3) ?? [];
  const agreements = tot?.items.filter((i) => i.mine === i.theirs).slice(0, 3) ?? [];

  const duelCard = (game: "trivia" | "technically", title: string, state: { label: string; note: string }, duel: DuelState, cls: string) => (
    <div className={`ice-game ${cls}`}>
      <span className="pill" style={{ background: "var(--yellow)", color: "var(--ink)" }}>20s TIMER</span>
      <h3 className="display">{title}</h3>
      <p>{state.note}</p>
      {duel && duel.status !== "done" ? (
        <Link href={`/duel/${duel.id}`} className="btn btn-yellow">
          {state.label}
        </Link>
      ) : (
        <div className="ice-buttons">
          {duel && (
            <Link href={`/duel/${duel.id}`} className="btn">
              Last results
            </Link>
          )}
          <form action={startDuel}>
            <input type="hidden" name="other" value={id} />
            <input type="hidden" name="game" value={game} />
            <button type="submit" className="btn btn-yellow">
              {duel ? "New round" : state.label}
            </button>
          </form>
        </div>
      )}
    </div>
  );

  return (
    <>
      <AppHeader />
      <main className="dots" style={{ padding: "40px 0 80px" }}>
        <div className="wrap">
          <p style={{ margin: "0 0 16px" }}>
            <Link href="/matches">&larr; Back to my matches</Link>
          </p>
          {error && (
            <p className="alert" role="alert">
              {error}
            </p>
          )}
          <ProfileView
            data={data}
            highlight={
              <div className="card icebreakers">
                <h2 className="legend">Break the ice</h2>
                <div className="ice-grid">
                  {duelCard("trivia", "Trivia Duel", triviaState, trivia as DuelState, "ice-trivia")}
                  {duelCard("technically", "Well, Technically…", techState, technically as DuelState, "ice-dnd")}
                </div>

                <div className="ice-section" id="ttl">
                  <h3 className="display ice-title">Two Truths &amp; a Lie</h3>
                  {!ttl?.ready ? (
                    <p className="hint" style={{ margin: 0 }}>
                      {name} hasn&rsquo;t written theirs yet. (Have you? It&rsquo;s on your Edit profile page.)
                    </p>
                  ) : ttl.guessed ? (
                    <>
                      <p className="ice-result display">
                        {ttl.correct ? "You spotted the lie!" : `${name} fooled you!`}
                      </p>
                      <ol className="ttl-list">
                        {ttl.statements?.map((s, i) => (
                          <li key={i} className={i === ttl.lie ? "ttl-lie" : "ttl-truth"}>
                            <span className="ttl-tag">{i === ttl.lie ? "LIE" : "TRUE"}</span> {s}
                          </li>
                        ))}
                      </ol>
                    </>
                  ) : (
                    <>
                      <p style={{ margin: "0 0 10px" }}>Two of these are true. Which one is the lie? You get one guess.</p>
                      <div className="answers">
                        {ttl.statements?.map((s, i) => (
                          <form key={i} action={guessTtl}>
                            <input type="hidden" name="target" value={id} />
                            <input type="hidden" name="pick" value={i} />
                            <button type="submit" className="answer-btn">
                              <span className="answer-letter">{i + 1}</span>
                              {s}
                            </button>
                          </form>
                        ))}
                      </div>
                    </>
                  )}
                </div>

                <div className="ice-section">
                  <h3 className="display ice-title">This or That</h3>
                  {tot && tot.both > 0 ? (
                    <>
                      <p className="ice-result display">
                        You agree on {tot.agree} of {tot.both}!
                      </p>
                      {agreements.length > 0 && (
                        <p style={{ margin: "0 0 6px" }}>
                          <strong>You both pick:</strong>{" "}
                          {agreements.map((i) => (i.mine === 0 ? i.a : i.b)).join(" · ")}
                        </p>
                      )}
                      {disagreements.length > 0 && (
                        <p style={{ margin: "0 0 10px" }}>
                          <strong>Debate material:</strong>{" "}
                          {disagreements
                            .map((i) => `you: ${i.mine === 0 ? i.a : i.b} / ${name}: ${i.theirs === 0 ? i.a : i.b}`)
                            .join(" · ")}
                        </p>
                      )}
                    </>
                  ) : (
                    <p style={{ margin: "0 0 10px" }}>
                      Answer some quick picks and see how much you and {name} agree.
                    </p>
                  )}
                  <Link href="/this-or-that" className="btn">
                    Play This or That
                  </Link>
                </div>

                <p className="ice-links">
                  Want to play together live? Set up a{" "}
                  <a href="https://roll20.net" target="_blank" rel="noopener noreferrer">
                    D&amp;D one-shot on Roll20 ↗
                  </a>{" "}
                  or a{" "}
                  <a href="https://boardgamearena.com" target="_blank" rel="noopener noreferrer">
                    game on Board Game Arena ↗
                  </a>{" "}
                  and send {name} the invite in chat.
                </p>
              </div>
            }
            actions={
              <>
                <Link href={`/chat/${id}`} className="btn btn-hero">
                  Message {name}
                </Link>
                <SafetyMenu target={id} name={name} back="/matches" />
              </>
            }
          />
        </div>
      </main>
    </>
  );
}
