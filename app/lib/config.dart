/// Public settings, passed at build time with --dart-define-from-file=env.json.
const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const supabaseKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
const siteUrl = String.fromEnvironment('SITE_URL');
const mcpUrl = '$supabaseUrl/functions/v1/mcp';

/// Raise this when the policy or terms change, and everyone is asked again.
const policyVersion = '1.1';
