// Model-picker groups for the live catalog (presentNativeModelMenu): Web Subscription and Enterprise submenus, BYOK rows
// with their list status and badges. The picker opening forces a refresh of the list it shows (15 s floor, single flight)
// and TTL-refreshes the rest; results land in ModelCatalog and show the next time the menu opens.
using System;
using System.Collections.Generic;
using System.Linq;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public static class ModelPicker
    {
        /// <summary>Called when the picker opens.</summary>
        public static void OnOpen()
        {
            string mode = AIConfig.Mode;
            if (mode == "subscription" || mode == "direct") ModelCatalog.RefreshForPicker(ModelCatalog.ActiveKey);
            if (mode == "subscription") Subscription.RevalidateSelection(Subscription.Active);
            foreach (var p in AIConfig.Catalog)
                if (!string.IsNullOrEmpty(AIConfig.KeyFor(p.Id)) || AIConfig.HasCustomUrl(p.Id)) ModelCatalog.Refresh(p.Id, false);
        }

        public static string Title(LiveModel m)
        {
            string name = string.IsNullOrEmpty(m.Name) ? AIConfig.FormatModelName(m.Id) : m.Name;
            return string.IsNullOrEmpty(m.Badge) ? name : name + "   " + m.Badge;
        }

        public static MenuItemSpec StatusRow(string key)
        {
            var st = ModelCatalog.Status(key);
            return new MenuItemSpec { Title = st.Summary(), Icon = st.IsLive ? "antenna.radiowaves.left.and.right" : st.State == "cached" ? "clock" : "wifi.slash", Disabled = true };
        }

        /// <summary>BYOK model rows of one provider: the live list (or the OFFLINE built-in list), the current id kept on top.</summary>
        public static List<MenuItemSpec> ByokModels(string pid, string mode, Action<string> pick)
        {
            var list = ModelCatalog.Models(pid);
            string cur = AIConfig.ModelFor(pid);
            if (cur.Length > 0 && !list.Any(m => m.Id == cur)) list.Insert(0, new LiveModel(cur, AIConfig.FormatModelName(cur), "CUSTOM"));
            var items = new List<MenuItemSpec> { StatusRow(pid) };
            items.AddRange(list.Take(150).Select(m => { var id = m.Id; return new MenuItemSpec { Title = Title(m), Checked = mode == "direct" && AIConfig.SelectedProvider == pid && cur == id, Action = () => pick(id) }; }));
            return items;
        }

        public static MenuItemSpec SubscriptionMenu(AppState app, string mode, Action<int> settings)
        {
            var kids = new List<MenuItemSpec>();
            string active = Subscription.Active;
            foreach (var sp in Subscription.Providers)
            {
                var p = sp;
                bool connected = Subscription.IsConnected(p.Id);
                if (!connected && !(p.Id == "chatgpt" || p.Id == "claude" || p.Id == "gemini" || p.Id == "copilot")) continue;
                string key = "sub:" + p.Id;
                var rows = new List<MenuItemSpec>();
                if (connected)
                {
                    string src = Subscription.Source(p.Id);
                    if (src != null) rows.Add(new MenuItemSpec { Title = src, Icon = "checkmark.seal.fill", Disabled = true });
                    rows.Add(StatusRow(key));
                    rows.Add(MenuItemSpec.Sep());
                    string cur = Subscription.ModelFor(p.Id);
                    var list = ModelCatalog.Models(key);
                    if (cur.Length > 0 && !list.Any(m => m.Id == cur)) list.Insert(0, new LiveModel(cur, AIConfig.FormatModelName(cur), "CUSTOM"));
                    foreach (var m in list.Take(150))
                    {
                        var id = m.Id;
                        rows.Add(new MenuItemSpec
                        {
                            Title = Title(m),
                            Checked = mode == "subscription" && active == p.Id && cur == id,
                            Action = () => { AIConfig.Mode = "subscription"; Subscription.Active = p.Id; Defaults.Set("ai_model_sub:" + p.Id, id); app.Notify("agentBar"); }
                        });
                    }
                    rows.Add(MenuItemSpec.Sep());
                    rows.Add(MenuItemSpec.Item("Fetch Live Models Now", "arrow.clockwise", () => ModelCatalog.Refresh(key, true)));
                }
                else rows.Add(MenuItemSpec.Item("Connect " + p.Short + " in Settings…", "person.badge.key", () => { Defaults.Set("ai_key_mode", "subscription"); Subscription.Active = p.Id; settings(2); }));
                kids.Add(new MenuItemSpec { Title = p.Short + (connected ? "" : " (Not connected)"), Icon = connected ? "person.crop.circle.badge.checkmark" : "person.crop.circle", Checked = mode == "subscription" && active == p.Id, Children = rows });
            }
            kids.Add(MenuItemSpec.Sep());
            kids.Add(MenuItemSpec.Item("Manage Subscriptions in Settings...", "gearshape", () => { Defaults.Set("ai_key_mode", "subscription"); settings(2); }));
            return new MenuItemSpec { Title = "Subscription (ChatGPT, Claude, Gemini)", Icon = "person.crop.circle", Checked = mode == "subscription", Children = kids };
        }

        public static MenuItemSpec EnterpriseMenu(AppState app, string mode, Action<int> settings)
        {
            var kids = new List<MenuItemSpec>();
            if (Enterprise.IsConfigured)
            {
                kids.Add(new MenuItemSpec { Title = Enterprise.Label + " · " + (Enterprise.Mode == Enterprise.CustomGateway ? Enterprise.CustomGatewayUrl : Enterprise.DotminiUrl), Icon = "checkmark.seal.fill", Disabled = true });
                kids.Add(MenuItemSpec.Sep());
                string cur = Enterprise.Model;
                var list = ModelCatalog.Models("enterprise");
                if (cur.Length > 0 && !list.Any(m => m.Id == cur)) list.Insert(0, new LiveModel(cur, cur, ""));
                foreach (var m in list.Take(150))
                {
                    var id = m.Id;
                    kids.Add(new MenuItemSpec { Title = Title(m), Checked = mode == "enterprise" && cur == id, Action = () => { AIConfig.Mode = "enterprise"; Enterprise.Model = id; app.Notify("agentBar"); } });
                }
                kids.Add(MenuItemSpec.Item("Enter Gateway Model ID...", null, () =>
                {
                    var id = Prompt.Ask("Enterprise Model", "Model / deployment id served by your gateway:", Enterprise.Model);
                    if (!string.IsNullOrWhiteSpace(id)) { AIConfig.Mode = "enterprise"; Enterprise.Model = id.Trim(); app.Notify("agentBar"); }
                }));
                kids.Add(MenuItemSpec.Sep());
            }
            else kids.Add(new MenuItemSpec { Title = "No Enterprise gateway configured yet", Disabled = true });
            kids.Add(MenuItemSpec.Item("Open 1-Click Enterprise API Hub…", "building.2", () => { Defaults.Set("ai_key_mode", "enterprise"); settings(2); }));
            return new MenuItemSpec { Title = "Enterprise API (Vertex AI, Azure, Bedrock, LiteLLM)", Icon = "building.2", Checked = mode == "enterprise", Children = kids };
        }
    }
}
