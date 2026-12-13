"use server";

import { redirect } from "next/navigation";
import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function client() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");
  return supabase;
}

// Save my Two Truths & a Lie (from Edit profile).
export async function saveTtl(formData: FormData) {
  const supabase = await client();
  const { error } = await supabase.rpc("set_my_ttl", {
    s1: String(formData.get("s1") ?? ""),
    s2: String(formData.get("s2") ?? ""),
    s3: String(formData.get("s3") ?? ""),
    lie: Number(formData.get("lie") ?? -1),
  });
  if (error) redirect(`/profile/edit?ttl_error=${encodeURIComponent(error.message)}#ttl`);
  redirect("/profile/edit?ttl_saved=1#ttl");
}

// Guess which of a match's three statements is the lie.
export async function guessTtl(formData: FormData) {
  const supabase = await client();
  const target = String(formData.get("target") ?? "");
  if (!UUID.test(target)) redirect("/matches");
  const { error } = await supabase.rpc("guess_ttl", { target, pick: Number(formData.get("pick") ?? -1) });
  revalidatePath(`/people/${target}`);
  if (error) redirect(`/people/${target}?error=${encodeURIComponent(error.message)}#ttl`);
  redirect(`/people/${target}#ttl`);
}
