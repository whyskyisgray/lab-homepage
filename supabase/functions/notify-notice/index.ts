// Sends a notice by email to every approved member.
// Called from the Admin page right after a notice is saved. Only administrators may call it.
import { createClient } from "npm:@supabase/supabase-js@2.118.0";
import nodemailer from "npm:nodemailer@6.9.16";

const SUPABASE_URL = "https://zwonzhskvokkqxusutpm.supabase.co";
const PUBLISHABLE_KEY = "sb_publishable_1uPVcO_uG8-xpO2o3N-hxQ_zAdCJLsB";
const SENDER = "whyskyisgray@gmail.com";
const SITE = "https://whyskyisgray.github.io/lab-homepage/";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

function escapeHtml(text: string) {
  return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const auth = req.headers.get("Authorization") ?? "";
    if (!auth.startsWith("Bearer ")) return json({ error: "Log in first." }, 401);

    // Everything below runs with the caller's own rights, so the database rules still apply.
    const sb = createClient(SUPABASE_URL, PUBLISHABLE_KEY, {
      global: { headers: { Authorization: auth } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: who, error: whoError } = await sb.auth.getUser(auth.slice(7));
    if (whoError || !who?.user) return json({ error: "The session is not valid. Log in again." }, 401);

    const { data: me } = await sb.from("profiles").select("role,status").eq("id", who.user.id).maybeSingle();
    if (!me || me.role !== "admin" || me.status !== "approved") {
      return json({ error: "Only administrators can send notice emails." }, 403);
    }

    const { id } = await req.json();
    const { data: notice } = await sb.from("notices").select("id,title,body").eq("id", id).maybeSingle();
    if (!notice) return json({ error: "The notice was not found." }, 404);

    const { data: people } = await sb.from("profiles").select("email").eq("status", "approved");
    const recipients = [...new Set((people ?? []).map((p: { email: string }) => p.email).filter(Boolean))];
    if (!recipients.length) return json({ sent: 0 });

    const password = Deno.env.get("GMAIL_APP_PASSWORD");
    if (!password) return json({ error: "The Gmail app password has not been set yet." }, 500);

    const transport = nodemailer.createTransport({
      host: "smtp.gmail.com",
      port: 465,
      secure: true,
      auth: { user: SENDER, pass: password.replace(/\s+/g, "") },
    });
    const body = notice.body || "";
    await transport.sendMail({
      from: `"Plant Bioinformatics Lab." <${SENDER}>`,
      to: SENDER,
      bcc: recipients,
      subject: `[Plant Bioinformatics Lab.] ${notice.title}`,
      text: `${notice.title}\n\n${body}\n\n${SITE}`,
      html: `<h2 style="font-family:sans-serif">${escapeHtml(notice.title)}</h2>` +
        `<div style="font-family:sans-serif;font-size:15px;line-height:1.6;white-space:pre-wrap">${escapeHtml(body)}</div>` +
        `<p style="font-family:sans-serif;font-size:13px;color:#6e6e73;margin-top:24px">Plant Bioinformatics Lab. <a href="${SITE}">${SITE}</a></p>`,
    });
    return json({ sent: recipients.length });
  } catch (e) {
    return json({ error: String((e as Error)?.message ?? e) }, 500);
  }
});
