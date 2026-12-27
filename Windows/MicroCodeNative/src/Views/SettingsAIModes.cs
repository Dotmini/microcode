// Settings → AI & Agent: the Web Subscription and Enterprise panels (SubscriptionAuthManager / EnterpriseAIAuthService UI).
// Credentials are written straight to Windows Credential Manager by their own Connect / Save Key buttons; they are never
// staged in the sheet's pending settings (which end up in settings.json). Mode, provider and model choices are staged as
// usual and applied by Save Changes.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public partial class SettingsSheet
    {
        string _subToken = "", _subStatus = "", _entKey = "", _entStatus = "";
        readonly Dictionary<string, Subscription.ProbeResult> _probes = new Dictionary<string, Subscription.ProbeResult>();
        bool _probing;

        UIElement SubscriptionPanel()
        {
            var t = Theme.Current;
            string pid = Get("subscriptionActiveProvider", Subscription.Active);
            var info = Subscription.Info(pid);
            string key = "sub:" + pid;
            var s = V.VLead(12); s.Align = Cross.Stretch;
            s.Children.Add(V.H(8, Sym.Icon("person.crop.circle", 12, t.Primary, FontWeights.SemiBold), V.T("Web Subscription", 13, FontWeights.SemiBold, t.Primary),
                V.Box(V.T("Isolated from BYOK keys", 9.5, FontWeights.SemiBold, t.Secondary), V.P(6, 2), t.P(0.08), 4)));
            s.Children.Add(V.Wrap(V.T("Use the plan you already pay for. Requests in this mode use only the subscription's own sign-in — never a Direct API key — and a missing sign-in is an error, not a silent fallback.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));

            var lbl1 = V.T("Subscription:", 12, FontWeights.Medium, t.Primary); lbl1.Width = 110;
            s.Children.Add(V.Self(V.H(8, lbl1, V.Flex(PopUp(info.Name + (Subscription.IsConnected(pid) ? "  ✓" : ""), Subscription.Providers.Select(p => p.Name + (Subscription.IsConnected(p.Id) ? "  ✓" : "")), n =>
            {
                var p = Subscription.Providers.First(x => n.StartsWith(x.Name));
                Set("subscriptionActiveProvider", p.Id); _subToken = ""; _subStatus = ""; Rerender();
            }, double.NaN))), Cross.Stretch));

            // connection status + help
            string src = Subscription.Source(pid);
            s.Children.Add(V.H(6, V.Dot(6, src != null ? t.SysGreen : t.P(0.35)), V.T(src ?? "Not connected", 11.5, FontWeights.SemiBold, src != null ? t.Primary : t.Secondary)));
            s.Children.Add(V.Wrap(V.T(Help(pid), 11, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            if (pid == "claude" && Subscription.HasClaudeCodeLogin() && src == null)
                s.Children.Add(V.Wrap(V.T("Claude Code is signed in on this PC with a Pro / Max plan. Its token stays with the CLI — run `claude setup-token` and paste the token here.", 11, FontWeights.Medium, t.SysOrange), TextAlignment.Left));

            var lbl2 = V.T("Credential:", 12, FontWeights.Medium, t.Primary); lbl2.Width = 110;
            var field = Field(Placeholder(pid), _subToken, true, v => _subToken = v, double.NaN);
            var connect = SmallBtn("Connect", "link", () =>
            {
                string err = Subscription.SaveToken(pid, _subToken);
                _subStatus = err ?? "✓ Saved to Windows Credential Manager (sub." + pid + ")";
                _subToken = "";
                RunAsync(() => ModelCatalog.Refresh(key, true));
            });
            var row = V.H(8, lbl2, V.Flex(field), connect);
            if (Subscription.Token(pid) != null) row.Children.Add(SmallBtn("Disconnect", null, () => { Subscription.Disconnect(pid); _subStatus = "Removed the stored credential for " + info.Short + "."; Rerender(); }));
            s.Children.Add(V.Self(row, Cross.Stretch));
            if (_subStatus.Length > 0) s.Children.Add(V.T(_subStatus, 10.5, FontWeights.Medium, _subStatus.StartsWith("✓") || _subStatus.StartsWith("Removed") ? t.SysGreen : t.SysOrange));

            // live model list
            s.Children.Add(V.Line(t.Op(t.Separator, 0.6), true));
            var st = ModelCatalog.Status(key);
            string cur = Get("ai_model_sub:" + pid, Subscription.ModelFor(pid));
            var models = ModelCatalog.Models(key);
            if (cur.Length > 0 && !models.Any(m => m.Id == cur)) models.Insert(0, new LiveModel(cur, AIConfig.FormatModelName(cur), "CUSTOM"));
            var picked = models.FirstOrDefault(m => m.Id == cur);
            var picker = V.Button(V.Box(V.H(6, V.Flex(V.T(picked != null ? ModelPicker.Title(picked) : "Choose a model…", 13, FontWeights.Normal, t.Primary)), Sym.Icon("chevron.up.chevron.down", 9, t.Secondary, FontWeights.SemiBold)), V.P(9, 3), t.P(0.12), 5, t.P(0.06), 0.5), null);
            picker.MenuItems = () =>
            {
                var items = models.Take(200).Select(m => { var id = m.Id; return new MenuItemSpec { Title = ModelPicker.Title(m), Checked = id == cur, Action = () => { Set("ai_model_sub:" + pid, id); Rerender(); } }; }).ToList();
                items.Add(MenuItemSpec.Sep());
                items.Add(MenuItemSpec.Item("Custom model id…", null, () => { var m = Prompt.Ask("Custom Model", "Model id served by " + info.Short + ":", cur); if (!string.IsNullOrWhiteSpace(m)) { Set("ai_model_sub:" + pid, m.Trim()); Rerender(); } }));
                return items;
            };
            var lbl3 = V.T("Model:", 12, FontWeights.Medium, t.Primary); lbl3.Width = 110;
            var fetch = SmallBtn(st.IsRefreshing ? "Fetching…" : "Fetch Live Models", "arrow.clockwise", () => RunAsync(() => ModelCatalog.Refresh(key, true)));
            s.Children.Add(V.Self(V.H(8, lbl3, V.Flex(picker), fetch), Cross.Stretch));
            s.Children.Add(V.T(st.Summary(), 10.5, FontWeights.Medium, st.IsLive ? t.SysGreen : st.State == "cached" ? t.SysOrange : t.Secondary));

            // health probe
            Subscription.ProbeResult pr;
            _probes.TryGetValue(pid, out pr);
            var test = SmallBtn(_probing ? "Testing…" : "Test Connection", "bolt.horizontal.fill", () =>
            {
                if (_probing) return;
                _probing = true; Rerender();
                RunAsync(async () => { try { var r = await Subscription.Probe(pid); _probes[pid] = r; } finally { _probing = false; } });
            });
            var probeRow = V.H(8, test);
            if (pr != null)
                probeRow.Children.Add(V.Shrink(V.T(Subscription.ProbeHint(pr.Status) + (pr.HttpCode.HasValue ? " · HTTP " + pr.HttpCode.Value : "") + (pr.LatencyMs > 0 ? " · " + pr.LatencyMs + " ms" : "") + (string.IsNullOrEmpty(pr.Message) ? "" : " · " + pr.Message),
                    10.5, FontWeights.Medium, pr.Status == "ok" ? t.SysGreen : t.SysOrange)));
            s.Children.Add(probeRow);
            if (SubscriptionGateway.Running)
                s.Children.Add(V.Mono("Local subscription gateway: 127.0.0.1:" + SubscriptionGateway.Port + " (loopback, per-launch token, " + SubscriptionGateway.RoutedRequests + " requests)", 9.5, FontWeights.Normal, t.Secondary));
            return V.Self(V.Box(s, V.P(16), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch);
        }

        static string Help(string pid)
        {
            switch (pid)
            {
                case "chatgpt": return "Uses your Codex CLI sign-in automatically (%USERPROFILE%\\.codex\\auth.json — run `codex login`). The token refreshes on its own. You can also paste an OpenAI API key.";
                case "claude": return "Run `claude setup-token` in a terminal and paste the sk-ant-oat… token it prints. MicroCode never reads the Claude Code CLI's own token.";
                case "gemini": return "Uses the Antigravity (Google AI Ultra) or Gemini CLI sign-in in %USERPROFILE%\\.gemini automatically — the list below is your account's own models and quota. You can also paste a Gemini API key.";
                case "copilot": return "Paste a GitHub token of an account with GitHub Copilot (or set COPILOT_TOKEN). It is exchanged for a short-lived Copilot session token.";
                default: return "Paste the subscription / coding-plan API key from your " + Subscription.Info(pid).Short + " account. It is sent only to " + Subscription.BaseUrl(pid) + ".";
            }
        }

        static string Placeholder(string pid)
        {
            switch (pid)
            {
                case "chatgpt": return "Optional: OpenAI API key or ChatGPT session token";
                case "claude": return "sk-ant-oat… (from claude setup-token)";
                case "gemini": return "Optional: Gemini API key (AIza…)";
                case "copilot": return "GitHub token (ghp_… / gho_…)";
                default: return "Subscription API key";
            }
        }

        UIElement EnterprisePanel()
        {
            var t = Theme.Current;
            bool managed = Enterprise.IsManaged;
            string mode = managed ? Enterprise.Mode : Get("enterprise_connection_mode", Enterprise.Mode);
            var s = V.VLead(12); s.Align = Cross.Stretch;
            s.Children.Add(V.H(8, Sym.Icon("building.2", 12, t.Primary, FontWeights.SemiBold), V.T("Enterprise Connect Hub", 13, FontWeights.SemiBold, t.Primary),
                V.Box(V.T(managed ? "MANAGED BY POLICY" : "VPC GATEWAY", 9.5, FontWeights.SemiBold, t.Secondary), V.P(6, 2), t.P(0.08), 4)));
            s.Children.Add(V.Wrap(V.T("Route AI & Agent requests through your organisation's gateway: Dotmini Cloud Enterprise (Zero Data Retention, org billing) or any OpenAI-compatible endpoint (Azure OpenAI, LiteLLM, an internal VPC proxy). Keys are stored in Windows Credential Manager.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            if (managed) s.Children.Add(V.Wrap(V.T("These settings are set by your organisation (HKLM\\Software\\Policies\\Dotmini\\MicroCode).", 11, FontWeights.Medium, t.SysOrange), TextAlignment.Left));
            if (mode == Enterprise.GeminiVertex)
                s.Children.Add(V.Wrap(V.T("Google Gemini Enterprise (Vertex AI) service-account sign-in is not available on Windows — put a Custom Enterprise Gateway in front of Vertex AI instead.", 11, FontWeights.Medium, t.SysOrange), TextAlignment.Left));

            int idx = mode == Enterprise.DotminiEnterprise ? 0 : mode == Enterprise.CustomGateway ? 1 : 2;
            if (!managed)
                s.Children.Add(V.Self(Segmented(new[] { "Dotmini Cloud Enterprise", "Custom Gateway (VPC / Azure)", "Off" }, idx, i =>
                {
                    Set("enterprise_connection_mode", i == 0 ? Enterprise.DotminiEnterprise : i == 1 ? Enterprise.CustomGateway : Enterprise.Disabled);
                    _entKey = ""; _entStatus = ""; Rerender();
                }), Cross.Stretch));

            Func<string, string, string, bool, UIElement> textRow = (label, settingKey, current, isUrl) =>
            {
                var l = V.T(label, 12, FontWeights.Medium, t.Primary); l.Width = 110;
                UIElement f = managed ? (UIElement)V.Mono(current, 11, FontWeights.Normal, t.Secondary)
                    : Field(isUrl ? "https://llm.example.com/v1" : "", Get(settingKey, current), false, v => Set(settingKey, v), double.NaN);
                return V.Self(V.H(8, l, V.Flex(f)), Cross.Stretch);
            };

            if (mode == Enterprise.DotminiEnterprise || mode == Enterprise.CustomGateway)
            {
                bool custom = mode == Enterprise.CustomGateway;
                string urlKey = custom ? "enterprise_custom_gateway_url" : "enterprise_dotmini_url";
                string urlNow = custom ? Enterprise.CustomGatewayUrl : Enterprise.DotminiUrl;
                s.Children.Add(textRow("Gateway URL:", urlKey, urlNow, true));
                string urlErr = Enterprise.ValidateUrl(Get(urlKey, urlNow));
                if (urlErr != null) s.Children.Add(V.T(urlErr, 10.5, FontWeights.Medium, t.SysOrange));
                if (!custom) s.Children.Add(textRow("Organization ID:", "enterprise_org_id", Enterprise.OrgId, false));

                string stored = custom ? Enterprise.CustomKey : Enterprise.DotminiKey;
                var kl = V.T("API Key:", 12, FontWeights.Medium, t.Primary); kl.Width = 110;
                var kf = Field(stored != null ? "Stored " + CredentialStore.Mask(stored) + " — paste to replace" : custom ? "Gateway key (Bearer)" : "sk-dotmini-ent-…", _entKey, true, v => _entKey = v, double.NaN);
                var save = SmallBtn("Save Key", "key", () =>
                {
                    string err = custom ? Enterprise.SaveCustomKey(_entKey) : Enterprise.SaveDotminiKey(_entKey);
                    _entStatus = err ?? (string.IsNullOrWhiteSpace(_entKey) ? "Removed the stored key." : "✓ Saved to Windows Credential Manager");
                    _entKey = ""; Rerender();
                });
                s.Children.Add(V.Self(V.H(8, kl, V.Flex(kf), save), Cross.Stretch));
                if (_entStatus.Length > 0) s.Children.Add(V.T(_entStatus, 10.5, FontWeights.Medium, _entStatus.StartsWith("✓") ? t.SysGreen : t.SysOrange));
                if (!custom && stored == null) s.Children.Add(V.T(DotminiCloud.HasCredential ? "No enterprise key: requests use your Dotmini sign-in." : "Add an enterprise key or sign in to Dotmini Cloud.", 10.5, FontWeights.Normal, t.Secondary));

                s.Children.Add(Checkbox("Zero Data Retention (X-Dotmini-ZDR)", "enterprise_zdr_enabled", true));

                // model: typed id, or the gateway's own /models on request
                var ml = V.T("Model:", 12, FontWeights.Medium, t.Primary); ml.Width = 110;
                var est = ModelCatalog.Status("enterprise");
                var fetch = SmallBtn(est.IsRefreshing ? "Fetching…" : "Save & Fetch Models", "arrow.clockwise", () =>
                {
                    if (!managed)
                    {
                        Enterprise.Mode = mode;
                        if (custom) Enterprise.CustomGatewayUrl = Get(urlKey, urlNow); else { Enterprise.DotminiUrl = Get(urlKey, urlNow); Enterprise.OrgId = Get("enterprise_org_id", Enterprise.OrgId); }
                    }
                    RunAsync(() => ModelCatalog.Refresh("enterprise", true));
                });
                string curModel = Get("ai_model_enterprise", Enterprise.Model);
                var live = ModelCatalog.HasLiveList("enterprise") ? ModelCatalog.Models("enterprise") : new List<LiveModel>();
                UIElement modelCtl;
                if (live.Count > 0)
                {
                    var pick = V.Button(V.Box(V.H(6, V.Flex(V.T(curModel.Length > 0 ? curModel : "Choose a model…", 13, FontWeights.Normal, t.Primary)), Sym.Icon("chevron.up.chevron.down", 9, t.Secondary, FontWeights.SemiBold)), V.P(9, 3), t.P(0.12), 5, t.P(0.06), 0.5), null);
                    pick.MenuItems = () =>
                    {
                        var items = live.Select(m => { var id = m.Id; return new MenuItemSpec { Title = id, Checked = id == curModel, Action = () => { Set("ai_model_enterprise", id); Rerender(); } }; }).ToList();
                        items.Add(MenuItemSpec.Sep());
                        items.Add(MenuItemSpec.Item("Custom model id…", null, () => { var m = Prompt.Ask("Enterprise Model", "Model / deployment id:", curModel); if (!string.IsNullOrWhiteSpace(m)) { Set("ai_model_enterprise", m.Trim()); Rerender(); } }));
                        return items;
                    };
                    modelCtl = pick;
                }
                else modelCtl = Field("Model / deployment id, e.g. gpt-4.1", curModel, false, v => Set("ai_model_enterprise", v.Trim()), double.NaN);
                s.Children.Add(V.Self(V.H(8, ml, V.Flex(modelCtl), fetch), Cross.Stretch));
                if (est.LastAttempt.HasValue) s.Children.Add(V.T(est.Summary(), 10.5, FontWeights.Medium, est.IsLive ? t.SysGreen : t.SysOrange));
            }
            return V.Self(V.Box(s, V.P(16), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch);
        }
    }
}
