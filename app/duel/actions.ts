"use server";

import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const GAMES = ["trivia", "technically"];

async function client() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");
  return supabase;
}

// Start (or continue) a timed duel with a match: "trivia" or "technically".
export async function startDuel(formData: FormData) {
  const supabase = await client();
  const other = String(formData.get("other") ?? "");
  const game = String(formData.get("game") ?? "trivia");
  if (!UUID.test(other) || !GAMES.includes(game)) redirect("/matches");

  const { data, error } = await supabase.rpc("start_duel", { other, game });
  if (error || !data) {
    redirect(`/people/${other}?error=${encodeURIComponent(error?.message ?? "Couldn't start the game.")}`);
  }
  redirect(`/duel/${data}`);
}

// Lock in an answer (pick -1 = the timer ran out), then show the result.
export async function answerQuestion(formData: FormData) {
  const supabase = await client();
  const duel = String(formData.get("duel") ?? "");
  const idx = Number(formData.get("idx"));
  const pick = Number(formData.get("pick"));
  if (!UUID.test(duel)) redirect("/matches");

  const { error } = await supabase.rpc("answer_question", { did: duel, qidx: idx, pick });
  // A double-tap can send the same answer twice; the first one already counted.
  if (error && !/in order/i.test(error.message)) {
    redirect(`/duel/${duel}?error=${encodeURIComponent(error.message)}`);
  }
  redirect(`/duel/${duel}?last=${idx}`);
}
