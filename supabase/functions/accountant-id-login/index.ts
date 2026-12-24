import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const { accountant_id, password } = await req.json();
    const accountantId = String(accountant_id ?? "").trim();
    const secret = String(password ?? "");

    if (!accountantId || !secret || accountantId.length > 100 || secret.length > 200) {
      return json({ error: "Accountant ID या Password गलत है।" }, 400);
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !anonKey || !serviceRoleKey) {
      console.error("Missing required Supabase function environment variables");
      return json({ error: "Login सेवा अभी उपलब्ध नहीं है।" }, 500);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const auth = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: profile, error: profileError } = await admin
      .from("accountants")
      .select("auth_user_id,email,status")
      .eq("accountant_id", accountantId)
      .maybeSingle();

    if (profileError) {
      console.error("Accountant lookup failed:", profileError.message);
      return json({ error: "Login सेवा में समस्या है।" }, 500);
    }

    if (
      !profile ||
      String(profile.status ?? "").trim().toLowerCase() !== "active" ||
      !profile.email ||
      !profile.auth_user_id
    ) {
      return json({ error: "Accountant ID या Password गलत है, अथवा खाता Active नहीं है।" }, 401);
    }

    const { data, error } = await auth.auth.signInWithPassword({
      email: String(profile.email).trim().toLowerCase(),
      password: secret,
    });

    if (error || !data.session || data.user?.id !== profile.auth_user_id) {
      if (error) console.warn("Accountant password sign-in rejected:", error.message);
      return json({ error: "Accountant ID या Password गलत है।" }, 401);
    }

    return json({
      session: {
        access_token: data.session.access_token,
        refresh_token: data.session.refresh_token,
        expires_at: data.session.expires_at,
        expires_in: data.session.expires_in,
        token_type: data.session.token_type,
      },
      accountant: { accountant_id: accountantId },
    });
  } catch (error) {
    console.error("Accountant ID login error:", error);
    return json({ error: "Login अनुरोध पूरा नहीं हो सका।" }, 500);
  }
});
