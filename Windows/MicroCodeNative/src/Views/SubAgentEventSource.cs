// Adapters from the SubAgent Monitor and Agent & Ecosystem screens to the ACP stream's API (src/Agent/SubAgentHarness.cs,
// src/Agent/AcpDiscovery.cs on claude/windows-parity-acp). Compiled only with ACP_SUBAGENT_API: once that API is merged,
// define the symbol (csc /define:ACP_SUBAGENT_API) or delete the #if lines, and SubAgentSources.Current /
// InferenceEngineDiscovery.Scan switch to these implementations. Harness events fire on any thread; the monitor marshals
// Changed to its Dispatcher.
#if ACP_SUBAGENT_API
using System;
using System.Collections.Generic;
using System.Linq;

namespace MicroCode.Views
{
    public class EventSubAgentSource : ISubAgentSource
    {
        public List<SubAgentSnapshot> List()
        {
            var list = new List<SubAgentSnapshot>();
            foreach (var i in SubAgentHarness.ListSubagents())
            {
                List<string> log;
                lock (i.LogMessages) log = new List<string>(i.LogMessages);
                list.Add(new SubAgentSnapshot
                {
                    Id = i.Id, Role = i.Role, TypeName = i.TypeName, Model = i.Model, State = i.Status ?? "running",
                    Detail = !string.IsNullOrEmpty(i.Error) ? i.Error : (string.IsNullOrEmpty(i.StateDetail) ? null : i.StateDetail),
                    CurrentTool = i.CurrentTool, Prompt = i.Prompt ?? "", Report = string.IsNullOrEmpty(i.Result) ? null : i.Result, Error = i.Error,
                    TokensUsed = i.TokensUsed, StartedAt = i.CreatedAt, FinishedAt = i.FinishedAt, Log = log
                });
            }
            return list;
        }

        public void Kill(string id) { SubAgentHarness.KillSubagent(id); }
        public void KillAll() { SubAgentHarness.KillAll(); }

        public event Action Changed
        {
            add { SubAgentHarness.Changed += value; }
            remove { SubAgentHarness.Changed -= value; }
        }
    }

    /// <summary>Inference Models tab from AcpEcosystemDiscovery (Refresh blocks, so Scan runs off the UI thread).</summary>
    public static class AcpEngineSource
    {
        public static List<InferenceEngine> Scan()
        {
            AcpEcosystemDiscovery.Refresh(false);
            return AcpEcosystemDiscovery.Engines.Select(e => new InferenceEngine
            {
                Name = e.Name, Source = string.IsNullOrEmpty(e.BinaryPath) ? (e.Details ?? "") : e.BinaryPath, ActiveModel = e.ActiveModel,
                Installed = e.IsInstalled, Models = e.Models.Select(m => m.Id).ToList()
            }).ToList();
        }
    }
}
#endif
