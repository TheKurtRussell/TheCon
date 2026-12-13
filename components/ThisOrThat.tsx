"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";

type Item = { id: number; a: string; b: string };

// Quick-fire picks. Each tap saves straight away.
export default function ThisOrThat({ items }: { items: Item[] }) {
  const router = useRouter();
  const [index, setIndex] = useState(0);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const item = items[index];

  async function choose(pick: 0 | 1) {
    if (!item || saving) return;
    setSaving(true);
    setError(null);
    const { error: rpcError } = await createClient().rpc("tot_answer", { item: item.id, pick });
    setSaving(false);
    if (rpcError) return setError(rpcError.message);
    if (index + 1 >= items.length) {
      router.refresh(); // load the next batch and update progress
      setIndex(0);
    } else {
      setIndex(index + 1);
    }
  }

  if (!item) {
    return <p style={{ fontSize: 17, margin: 0 }}>You&rsquo;ve answered them all. Nice!</p>;
  }

  return (
    <div className="tot">
      <p className="q-meta" style={{ textAlign: "center" }}>
        {index + 1} of {items.length} in this round
      </p>
      <div className="tot-row">
        <button type="button" className="tot-choice tot-a" onClick={() => choose(0)} disabled={saving}>
          {item.a}
        </button>
        <span className="display tot-or" aria-hidden="true">or</span>
        <button type="button" className="tot-choice tot-b" onClick={() => choose(1)} disabled={saving}>
          {item.b}
        </button>
      </div>
      {error && (
        <p className="alert" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}
