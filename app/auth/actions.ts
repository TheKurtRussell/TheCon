"use server";

import { headers } from "next/headers";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { supabaseEnv, MISSING_ENV_MESSAGE } from "@/lib/supabase/env";

function back(path: string, message: string): never {
  redirect(`${path}?error=${encodeURIComponent(message)}`);
}

function ageFrom(birthdate: string): number | null {
  const born = new Date(`${birthdate}T00:00:00`);
  if (Number.isNaN(born.getTime())) return null;
  const now = new Date();
  let age = now.getFullYear() - born.getFullYear();
  const beforeBirthday =
    now.getMonth() < born.getMonth() ||
    (now.getMonth() === born.getMonth() && now.getDate() < born.getDate());
  if (beforeBirthday) age -= 1;
  return age;
}

// Back to sign-up with a message, keeping the invite code they typed.
function signupBack(message: string, invite: string): never {
  const params = new URLSearchParams({ error: message });
  if (invite) params.set("invite", invite);
  redirect(`/signup?${params.toString()}`);
}

export async function signUp(formData: FormData) {
  if (!supabaseEnv()) back("/signup", MISSING_ENV_MESSAGE);

  const invite = String(formData.get("invite") ?? "").trim().toUpperCase().slice(0, 32);
  const email = String(formData.get("email") ?? "").trim();
  const password = String(formData.get("password") ?? "");
  const birthdate = String(formData.get("birthdate") ?? "");
  const agreed = formData.get("conduct") === "on";

  if (!email || !password || !birthdate) signupBack("Please fill in every field.", invite);
  if (password.length < 8) signupBack("Your password needs at least 8 characters.", invite);
  if (!agreed) signupBack("Please agree to the code of conduct to join.", invite);

  const age = ageFrom(birthdate);
  if (age === null || age > 120) signupBack("Please enter a real birthdate.", invite);
  if (age < 18) signupBack("The CON is for adults 18 and over.", invite);

  const origin = (await headers()).get("origin") ?? "";
  const supabase = await createClient();

  // Invite-only beta: check the code first so people get a clear message.
  // (The database checks it again when the account is created.)
  const { data: inviteOk } = await supabase.rpc("invite_code_ok", { try_code: invite });
  if (inviteOk === false) {
    signupBack(
      invite
        ? "That invite code isn't valid, has been used up, or has expired."
        : "The CON is invite-only right now. Please enter your invite code.",
      invite
    );
  }

  const { data, error } = await supabase.auth.signUp({
    email,
    password,
    options: {
      emailRedirectTo: `${origin}/auth/callback`,
      data: { birthdate, agreed_conduct_at: new Date().toISOString(), invite_code: invite },
    },
  });

  if (error) {
    // The database's invite check shows up as a generic "Database error".
    const message = /database error/i.test(error.message)
      ? "That invite code isn't valid, has been used up, or has expired."
      : error.message;
    signupBack(message, invite);
  }

  // Email confirmation is on (Supabase's default): ask them to check their inbox.
  if (!data.session) redirect("/signup?sent=1");

  redirect("/home");
}

export async function logIn(formData: FormData) {
  if (!supabaseEnv()) back("/login", MISSING_ENV_MESSAGE);

  const email = String(formData.get("email") ?? "").trim();
  const password = String(formData.get("password") ?? "");
  if (!email || !password) back("/login", "Enter your email and password.");

  const supabase = await createClient();
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error) back("/login", "That email and password don't match. Try again.");

  redirect("/home");
}

export async function logOut() {
  if (supabaseEnv()) {
    const supabase = await createClient();
    await supabase.auth.signOut();
  }
  redirect("/");
}
