"use client";

import { useEffect, useState } from "react";

// Shows the seconds left on a question. When it hits zero it submits the
// hidden "time's up" form. The database also checks the time, so changing
// this clock in the browser doesn't help anyone cheat.
export default function Countdown({ seconds, total, formId }: { seconds: number; total: number; formId: string }) {
  const [left, setLeft] = useState(seconds);

  useEffect(() => {
    if (left <= 0) {
      const form = document.getElementById(formId) as HTMLFormElement | null;
      form?.requestSubmit();
      return;
    }
    const t = setTimeout(() => setLeft((s) => s - 1), 1000);
    return () => clearTimeout(t);
  }, [left, formId]);

  const pct = Math.max(0, Math.min(100, (left / total) * 100));
  return (
    <div className={`countdown ${left <= 5 ? "countdown-low" : ""}`} role="timer" aria-live="off">
      <div className="countdown-bar" style={{ width: `${pct}%` }} />
      <span className="countdown-text">{left > 0 ? `${left}s` : "Time's up!"}</span>
    </div>
  );
}
