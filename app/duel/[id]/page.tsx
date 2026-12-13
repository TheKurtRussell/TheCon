import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { supabaseEnv } from "@/lib/supabase/env";
import AppHeader from "@/components/AppHeader";
import Countdown from "@/components/Countdown";
import { answerQuestion, startDuel } from "../actions";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const LETTERS = ["A", "B", "C", "D"];

type Question = {
  idx: number;
  question: string;
  choices: string[];
  fandom: string | null;
  answered: boolean;
  my_choice: number | null;
  timed_out: boolean;
  answer: number | null;
  explanation: string | null;
  their_choice: number | null;
  their_timed_out: boolean | null;
};

type Duel = {
  id: string;
  kind: "trivia" | "technically";
  status: "active" | "done";
  time_limit: number;
  other_id: string;
  other_name: string;
  total: number;
  my_count: number;
  their_count: number;
  my_score: number;
  their_score: number | null;
  questions: Question[];
};

const GAME_INFO = {
  trivia: { title: "Trivia Duel", tagline: "Five timed questions. Loser picks the first-date snack." },
  technically: {
    title: "Well, Technically…",
    tagline: "Each statement has one wrong detail. Spot it before time runs out. Loser picks the snack.",
  },
};

function pickText(q: Question, choice: number | null, timedOut: boolean | null) {
  if (timedOut) return "⏱ ran out of time";
  if (choice === null) return "no answer";
  return q.choices[choice];
}

export default async function DuelPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ last?: string; error?: string }>;
}) {
  if (!supabaseEnv()) redirect("/login");
  const { id } = await params;
  const { last, error } = await searchParams;
  if (!UUID.test(id)) notFound();

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  // Start the clock on my next question (does nothing if I'm finished).
  const { data: opened } = await supabase.rpc("open_question", { did: id });
  const clock = opened as { idx: number; seconds_left: number } | null;

  const { data } = await supabase.rpc("get_duel", { did: id });
  if (!data) notFound();
  const duel = data as Duel;
  const them = duel.other_name ?? "your match";
  const info = GAME_INFO[duel.kind] ?? GAME_INFO.trivia;
  const technically = duel.kind === "technically";

  const lastIdx = last !== undefined ? Number(last) : NaN;
  const lastQ = duel.questions.find((q) => q.idx === lastIdx && q.answered);
  const current = duel.status === "active" ? duel.questions[duel.my_count] : undefined;
  const secondsLeft = clock && current && clock.idx === current.idx ? clock.seconds_left : duel.time_limit;

  return (
    <>
      <AppHeader />
      <main className="dots" style={{ padding: "40px 0 80px" }}>
        <div className="wrap duel-wrap">
          <p style={{ margin: "0 0 12px" }}>
            <Link href={`/people/${duel.other_id}`}>&larr; Back to {them}</Link>
          </p>
          <h1 className="h2">{info.title}</h1>
          <p className="duel-sub">
            You vs <strong>{them}</strong>. {info.tagline}
          </p>

          <div className="scoreboard">
            <div className="score score-me">
              <span>YOU</span>
              <strong className="display">{duel.my_score}</strong>
              <small>
                {duel.my_count}/{duel.total} answered
              </small>
            </div>
            <span className="vs display" aria-hidden="true">VS</span>
            <div className="score score-them">
              <span>{them.toUpperCase()}</span>
              <strong className="display">{duel.status === "done" ? duel.their_score : "?"}</strong>
              <small>
                {duel.their_count}/{duel.total} answered
              </small>
            </div>
          </div>

          {error && (
            <p className="alert" role="alert">
              {error}
            </p>
          )}

          {lastQ && (
            <div
              className={`verdict ${!lastQ.timed_out && lastQ.my_choice === lastQ.answer ? "verdict-hit" : "verdict-miss"}`}
              role="status"
            >
              <p className="display verdict-title">
                {lastQ.timed_out
                  ? "Time's up!"
                  : lastQ.my_choice === lastQ.answer
                    ? technically
                      ? "Nailed it! +1 point"
                      : "Critical hit! +1 point"
                    : technically
                      ? "Not quite!"
                      : `Missed! It was ${lastQ.choices[lastQ.answer ?? 0]}.`}
              </p>
              {technically && lastQ.explanation && <p className="verdict-note">{lastQ.explanation}</p>}
              {!technically && lastQ.timed_out && (
                <p className="verdict-note">The answer was {lastQ.choices[lastQ.answer ?? 0]}.</p>
              )}
            </div>
          )}

          {current && (
            <section className="card question-card" aria-labelledby="q-text">
              <p className="q-meta">
                Question {current.idx + 1} of {duel.total}
                {current.fandom ? ` · ${current.fandom}` : " · General geekery"}
              </p>
              <Countdown key={current.idx} seconds={secondsLeft} total={duel.time_limit} formId="timeout-form" />
              {technically ? (
                <>
                  <blockquote id="q-text" className="statement">
                    {current.question}
                  </blockquote>
                  <p className="q-ask">One part of this is wrong. Which one?</p>
                </>
              ) : (
                <h2 id="q-text" className="q-text">
                  {current.question}
                </h2>
              )}
              <div className="answers">
                {current.choices.map((choice, i) => (
                  <form key={i} action={answerQuestion}>
                    <input type="hidden" name="duel" value={duel.id} />
                    <input type="hidden" name="idx" value={current.idx} />
                    <input type="hidden" name="pick" value={i} />
                    <button type="submit" className="answer-btn">
                      <span className="answer-letter">{LETTERS[i]}</span>
                      {technically ? <span>&ldquo;{choice}&rdquo;</span> : choice}
                    </button>
                  </form>
                ))}
              </div>
              <form id="timeout-form" action={answerQuestion} hidden>
                <input type="hidden" name="duel" value={duel.id} />
                <input type="hidden" name="idx" value={current.idx} />
                <input type="hidden" name="pick" value={-1} />
              </form>
            </section>
          )}

          {duel.status === "active" && !current && (
            <div className="card">
              <h2 className="legend">You&rsquo;re done!</h2>
              <p style={{ margin: 0, fontSize: 17 }}>
                Waiting for {them} to finish ({duel.their_count}/{duel.total}). Scores show once you&rsquo;ve both played.
              </p>
              <Link href={`/chat/${duel.other_id}`} className="btn" style={{ marginTop: 16 }}>
                Message {them}
              </Link>
            </div>
          )}

          {duel.status === "done" && (
            <>
              <div className="card results">
                <p className="display results-headline">
                  {duel.my_score > (duel.their_score ?? 0)
                    ? `You win! ${them} picks the snack.`
                    : duel.my_score < (duel.their_score ?? 0)
                      ? `${them} wins! You pick the snack.`
                      : "It's a tie! Split the snacks."}
                </p>
                <div className="actions" style={{ marginTop: 0 }}>
                  <form action={startDuel}>
                    <input type="hidden" name="other" value={duel.other_id} />
                    <input type="hidden" name="game" value={duel.kind} />
                    <button type="submit" className="btn btn-hero">
                      Rematch
                    </button>
                  </form>
                  <Link href={`/chat/${duel.other_id}`} className="btn">
                    Talk about it
                  </Link>
                </div>
              </div>

              <ol className="review">
                {duel.questions.map((q) => (
                  <li key={q.idx} className="card review-item">
                    <p className="q-meta">{q.fandom ?? "General geekery"}</p>
                    <p className="review-q">{q.question}</p>
                    {technically ? (
                      <p className="review-a">{q.explanation}</p>
                    ) : (
                      <p className="review-a">
                        Answer: <strong>{q.choices[q.answer ?? 0]}</strong>
                      </p>
                    )}
                    <p className="review-picks">
                      You: {!q.timed_out && q.my_choice === q.answer ? "✓" : "✗"} {pickText(q, q.my_choice, q.timed_out)} ·{" "}
                      {them}: {!q.their_timed_out && q.their_choice === q.answer ? "✓" : "✗"}{" "}
                      {pickText(q, q.their_choice, q.their_timed_out)}
                    </p>
                  </li>
                ))}
              </ol>
            </>
          )}
        </div>
      </main>
    </>
  );
}
