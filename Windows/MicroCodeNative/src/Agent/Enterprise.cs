// Enterprise mode (port of EnterpriseAIAuthService.swift, gateway part): Dotmini Cloud Enterprise (sk-dotmini-ent-… key,
// default https://api.dotmini.net/v1) or a Custom Enterprise Gateway (Azure OpenAI / LiteLLM / internal VPC, any
// OpenAI-compatible base URL + key). Machine policy (HKLM\Software\Policies\Dotmini\MicroCode, the Windows counterpart of
// the Mac MDM suite) wins over user policy (HKCU\…) and user settings. Keys live in Windows Credential Manager under
// dotmini.enterprise.cloud.key.v1 / dotmini.enterprise.custom.key.v1. Requests carry X-Dotmini-Enterprise, X-Dotmini-ZDR
// and X-Dotmini-Org-ID while enterprise is active. Vertex AI service-account auth and connection profiles are not ported.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.Http;
using System.Threading.Tasks;
using Microsoft.Win32;
using MicroCode.Core;

namespace MicroCode.Views
{
    public static class Enterprise
    {
        public const string Disabled = "disabled", DotminiEnterprise = "dotmini_enterprise", CustomGateway = "custom_gateway", GeminiVertex = "gemini_vertex";
        public const string DotminiKeyAccount = "dotmini.enterprise.cloud.key.v1", CustomKeyAccount = "dotmini.enterprise.custom.key.v1";
        const string PolicyKey = @"Software\Policies\Dotmini\MicroCode";

        /// <summary>Test hook: policy values instead of the registry.</summary>
        public static Dictionary<string, string> PolicyOverride;

        static string Policy(string name, out bool machine)
        {
            machine = false;
            if (PolicyOverride != null) { string v; machine = PolicyOverride.TryGetValue(name, out v); return machine ? v : null; }
            try
            {
                using (var k = Registry.LocalMachine.OpenSubKey(PolicyKey))
                {
                    var v = k != null ? k.GetValue(name) as string : null;
                    if (!string.IsNullOrWhiteSpace(v)) { machine = true; return v.Trim(); }
                }
                using (var k = Registry.CurrentUser.OpenSubKey(PolicyKey))
                {
                    var v = k != null ? k.GetValue(name) as string : null;
                    if (!string.IsNullOrWhiteSpace(v)) return v.Trim();
                }
            }
            catch { }
            return null;
        }

        static string Setting(string name, string def) { bool m; return Policy(name, out m) ?? Defaults.Str(name, def); }

        /// <summary>True when machine policy sets the connection mode (Settings shows the fields read-only).</summary>
        public static bool IsManaged { get { bool m; Policy("enterprise_connection_mode", out m); return m; } }

        public static string Mode
        {
            get
            {
                string m = Setting("enterprise_connection_mode", Disabled);
                return m == DotminiEnterprise || m == CustomGateway || m == GeminiVertex ? m : Disabled;
            }
            set { Defaults.Set("enterprise_connection_mode", value); }
        }

        public static string OrgId { get { return Setting("enterprise_org_id", "").Trim(); } set { Defaults.Set("enterprise_org_id", (value ?? "").Trim()); } }
        public static string DotminiUrl { get { return Setting("enterprise_dotmini_url", "https://api.dotmini.net/v1").Trim().TrimEnd('/'); } set { Defaults.Set("enterprise_dotmini_url", (value ?? "").Trim()); } }
        public static string CustomGatewayUrl { get { return Setting("enterprise_custom_gateway_url", "").Trim().TrimEnd('/'); } set { Defaults.Set("enterprise_custom_gateway_url", (value ?? "").Trim()); } }
        public static bool ZeroDataRetention { get { return Defaults.Bool("enterprise_zdr_enabled", true); } set { Defaults.Set("enterprise_zdr_enabled", value); } }

        public static string DotminiKey { get { return CredentialStore.Read(DotminiKeyAccount); } }
        public static string CustomKey { get { return CredentialStore.Read(CustomKeyAccount); } }

        /// <summary>Stores the Dotmini Cloud Enterprise key. Returns an error to show, or null.</summary>
        public static string SaveDotminiKey(string raw)
        {
            string k = AIConfig.CleanKey(raw);
            if (string.IsNullOrEmpty(k)) { CredentialStore.Delete(DotminiKeyAccount); return null; }
            if (!k.StartsWith("sk-dotmini-") && !k.StartsWith("mci-live-")) return "Invalid key format. Expected sk-dotmini-ent-… or sk-dotmini-…";
            return CredentialStore.Write(DotminiKeyAccount, k) ? null : "Windows Credential Manager refused the key (error " + CredentialStore.LastError + ").";
        }

        public static string SaveCustomKey(string raw)
        {
            string k = AIConfig.CleanKey(raw);
            if (string.IsNullOrEmpty(k)) { CredentialStore.Delete(CustomKeyAccount); return null; }
            return CredentialStore.Write(CustomKeyAccount, k) ? null : "Windows Credential Manager refused the key (error " + CredentialStore.LastError + ").";
        }

        /// <summary>An absolute http(s) URL, or an error.</summary>
        public static string ValidateUrl(string url)
        {
            Uri u;
            if (string.IsNullOrWhiteSpace(url)) return null;
            if (!Uri.TryCreate(url.Trim(), UriKind.Absolute, out u) || (u.Scheme != "https" && u.Scheme != "http")) return "Enter an absolute http(s) URL, e.g. https://llm.example.com/v1";
            if (!string.IsNullOrEmpty(u.UserInfo) || u.Query.Length > 1) return "Put credentials in the key field, not in the URL.";
            return null;
        }

        /// <summary>isEnterpriseActive: an enterprise connection mode is set.</summary>
        public static bool IsActive { get { return Mode != Disabled; } }

        public static bool CustomGatewayReady { get { return Mode == CustomGateway && CustomGatewayUrl.Length > 0 && ValidateUrl(CustomGatewayUrl) == null; } }

        public static bool IsConfigured
        {
            get
            {
                if (CustomGatewayReady) return true;
                if (Mode == DotminiEnterprise) return DotminiUrl.Length > 0 && (!string.IsNullOrEmpty(DotminiKey) || DotminiCloud.HasCredential);
                return false;
            }
        }

        public static string Model
        {
            get { string m = Defaults.Str("ai_model_enterprise", null); return string.IsNullOrWhiteSpace(m) ? (Mode == DotminiEnterprise ? DotminiCloud.DefaultModelId : "") : m; }
            set { Defaults.Set("ai_model_enterprise", value); }
        }

        public static string Label
        {
            get
            {
                switch (Mode)
                {
                    case DotminiEnterprise: return "Dotmini Cloud Enterprise";
                    case CustomGateway: return "Custom Enterprise Gateway";
                    case GeminiVertex: return "Google Gemini Enterprise (Vertex AI)";
                    default: return "Standard (Personal / Team)";
                }
            }
        }

        static AIException NotConfigured()
        {
            if (Mode == GeminiVertex)
                return new AIException(0, "Configure Vertex AI Project ID & Region (or run `gcloud auth application-default login`), or configure a Custom Enterprise Gateway in Settings → AI & Agent → Enterprise.", "ai");
            return new AIException(0, "No Enterprise gateway is configured. Open Settings → AI & Agent → Enterprise and enter your gateway's Base URL and key.", "ai");
        }

        /// <summary>Enterprise mode → the gateway endpoint (OpenAI-compatible, including Vertex AI OpenAI endpoint via gcloud ADC).</summary>
        public static async Task<AIEndpoint> Resolve(bool forceRefresh)
        {
            if (CustomGatewayReady)
                return new AIEndpoint { Provider = "enterprise", Format = "openai", BaseUrl = CustomGatewayUrl, Model = Model, Key = CustomKey, IsEnterprise = true };
            if (Mode == GeminiVertex)
            {
                string project = Defaults.Str("enterpriseVertexProject", Environment.GetEnvironmentVariable("GOOGLE_CLOUD_PROJECT") ?? "").Trim();
                string region = Defaults.Str("enterpriseVertexRegion", Environment.GetEnvironmentVariable("GOOGLE_CLOUD_LOCATION") ?? "us-central1").Trim();
                string token = (CredentialStore.Read("enterprise.vertex.token") ?? "").Trim();
                if (token.Length == 0)
                {
                    string legacy = Defaults.Str("enterpriseVertexToken", "").Trim();
                    if (legacy.Length > 0)
                    {
                        if (CredentialStore.Write("enterprise.vertex.token", legacy)) { Defaults.Remove("enterpriseVertexToken"); Defaults.Flush(); }
                        token = legacy;
                    }
                }
                if (token.Length == 0)
                {
                    try
                    {
                        var pr = StudioProcess.Run("gcloud", "auth application-default print-access-token", null, 5000, null);
                        if (pr.ExitCode == 0 && !string.IsNullOrWhiteSpace(pr.StdOut)) token = pr.StdOut.Trim();
                    }
                    catch { }
                }
                if (project.Length > 0 && token.Length > 0)
                {
                    string vBase = "https://" + region + "-aiplatform.googleapis.com/v1beta1/projects/" + project + "/locations/" + region + "/endpoints/openapi";
                    string vModel = Model.Contains("/") ? Model : ("google/" + Model);
                    return new AIEndpoint { Provider = "enterprise-vertex", Format = "openai", BaseUrl = vBase, Model = vModel, Key = token, IsEnterprise = true };
                }
            }
            if (Mode == DotminiEnterprise && DotminiUrl.Length > 0)
            {
                string key = DotminiKey;
                if (string.IsNullOrEmpty(key)) key = await DotminiCloud.Token(forceRefresh);
                if (string.IsNullOrEmpty(key)) throw new AIException(401, "Dotmini Cloud Enterprise needs an sk-dotmini-ent-… key or a Dotmini sign-in. Add it in Settings → AI & Agent → Enterprise.", "ai");
                return new AIEndpoint { Provider = "enterprise", Format = "openai", BaseUrl = DotminiUrl, Model = Model, Key = key, IsEnterprise = true };
            }
            throw NotConfigured();
        }

        /// <summary>applyEnterpriseHeaders: client id on Dotmini hosts; enterprise, ZDR and org headers while enterprise is active.</summary>
        public static void ApplyHeaders(HttpRequestMessage req)
        {
            string host = req.RequestUri != null ? req.RequestUri.Host.ToLowerInvariant() : "";
            if (host == "platform.dotmini.net" || host == "api.dotmini.net" || host == "microcode.dotmini.net" || host == "microai.dotmini.net")
            {
                req.Headers.Remove("X-Dotmini-Client");
                req.Headers.TryAddWithoutValidation("X-Dotmini-Client", DotminiNet.StandaloneAI ? "microcode-ai" : "microcode");
            }
            if (!IsActive) return;
            req.Headers.TryAddWithoutValidation("X-Dotmini-Enterprise", "true");
            if (ZeroDataRetention) req.Headers.TryAddWithoutValidation("X-Dotmini-ZDR", "true");
            string org = OrgId;
            if (org.Length > 0) req.Headers.TryAddWithoutValidation("X-Dotmini-Org-ID", org);
        }

        /// <summary>The gateway's /models (explicit "Fetch Models" in Settings; the Mac picker does not auto-refresh enterprise lists).</summary>
        public static async Task<ModelListOutcome> FetchModels()
        {
            AIEndpoint ep;
            try { ep = await Resolve(false); }
            catch (Exception ex) { return ModelListOutcome.Failed(ModelCatalog.Redact(ex.GetBaseException().Message)); }
            var h = new Dictionary<string, string> { { "Accept", "application/json" } };
            if (!string.IsNullOrEmpty(ep.Key)) h["Authorization"] = "Bearer " + ep.Key;
            if (IsActive) { h["X-Dotmini-Enterprise"] = "true"; if (ZeroDataRetention) h["X-Dotmini-ZDR"] = "true"; if (OrgId.Length > 0) h["X-Dotmini-Org-ID"] = OrgId; }
            var o = await ModelCatalog.FetchOpenAICompatible("enterprise", ep.BaseUrl, h, true);
            if (o.Kind == "live" && o.Source == null) o.Source = Label + " /models";
            return o;
        }
    }
}
