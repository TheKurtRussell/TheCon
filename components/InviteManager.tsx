import { headers } from "next/headers";
import { createInvite, setInviteActive, setInviteOnly } from "@/app/admin/actions";

type Invite = {
  code: string;
  note: string | null;
  max_uses: number;
  uses: number;
  active: boolean;
  expires_at: string | null;
  created_at: string;
};

// Invite codes section of the Moderation page.
export default async function InviteManager({
  invites,
  inviteOnly,
  made,
}: {
  invites: Invite[];
  inviteOnly: boolean;
  made?: string;
}) {
  const h = await headers();
  const host = h.get("x-forwarded-host") ?? h.get("host") ?? "";
  const proto = h.get("x-forwarded-proto") ?? "https";
  const linkFor = (code: string) => `${proto}://${host}/signup?invite=${encodeURIComponent(code)}`;
  const now = Date.now();

  return (
    <section className="card invites" aria-labelledby="invites-heading">
      <div className="invites-head">
        <h2 id="invites-heading" className="legend" style={{ margin: 0 }}>
          Invite codes
        </h2>
        <form action={setInviteOnly} className="inline-form">
          <input type="hidden" name="on" value={inviteOnly ? "false" : "true"} />
          <span className={`pill ${inviteOnly ? "status-open" : "status-closed"}`}>
            {inviteOnly ? "INVITE-ONLY: ON" : "OPEN SIGN-UP"}
          </span>
          <button type="submit" className="btn">
            {inviteOnly ? "Open sign-up to everyone" : "Switch back to invite-only"}
          </button>
        </form>
      </div>

      {made && (
        <div className="invite-made" role="status">
          <p style={{ margin: 0 }}>
            New code: <strong className="invite-code">{made}</strong>
          </p>
          <p style={{ margin: "6px 0 0", fontSize: 14 }}>
            Share this link and the code fills in automatically:
          </p>
          <input className="invite-link" readOnly value={linkFor(made)} aria-label="Invite link" />
        </div>
      )}

      <form action={createInvite} className="invite-create">
        <label className="field">
          Who&rsquo;s it for? (private note)
          <input name="note" maxLength={200} placeholder="e.g. Orlando D&D group" />
        </label>
        <label className="field">
          How many people can use it?
          <input name="max_uses" type="number" min={1} max={10000} defaultValue={1} />
        </label>
        <label className="field">
          Expires after (days, 0 = never)
          <input name="days_valid" type="number" min={0} max={365} defaultValue={14} />
        </label>
        <button type="submit" className="btn btn-yellow">
          Create code
        </button>
      </form>

      {invites.length > 0 && (
        <div className="invite-table-wrap">
          <table className="invite-table">
            <thead>
              <tr>
                <th scope="col">Code</th>
                <th scope="col">Note</th>
                <th scope="col">Used</th>
                <th scope="col">Expires</th>
                <th scope="col">Status</th>
                <th scope="col"><span className="sr-only">Actions</span></th>
              </tr>
            </thead>
            <tbody>
              {invites.map((inv) => {
                const expired = inv.expires_at ? new Date(inv.expires_at).getTime() < now : false;
                const full = inv.uses >= inv.max_uses;
                const status = !inv.active ? "Off" : expired ? "Expired" : full ? "Used up" : "Live";
                return (
                  <tr key={inv.code} className={status === "Live" ? "" : "invite-dim"}>
                    <td>
                      <strong className="invite-code">{inv.code}</strong>
                    </td>
                    <td>{inv.note ?? "—"}</td>
                    <td>
                      {inv.uses}/{inv.max_uses}
                    </td>
                    <td>
                      {inv.expires_at
                        ? new Date(inv.expires_at).toLocaleDateString("en-US", { month: "short", day: "numeric" })
                        : "Never"}
                    </td>
                    <td>{status}</td>
                    <td>
                      <form action={setInviteActive}>
                        <input type="hidden" name="code" value={inv.code} />
                        <input type="hidden" name="active" value={inv.active ? "false" : "true"} />
                        <button type="submit" className="link-button link-button-ink">
                          {inv.active ? "Turn off" : "Turn on"}
                        </button>
                      </form>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
