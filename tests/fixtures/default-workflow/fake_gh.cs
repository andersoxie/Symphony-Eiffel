// Native stand-in for both the tracker and the PowerShell publication hooks.
using System;
using System.IO;

public static class FakeGitHub
{
    const string Repo = "github.com/acme/lib.v2";
    const string Issues = "/repos/acme/lib.v2/issues";

    static void WriteUtf8(string text)
    {
        byte[] data = System.Text.Encoding.UTF8.GetBytes(text + "\n");
        Console.OpenStandardOutput().Write(data, 0, data.Length);
    }

    public static int Main(string[] args)
    {
        if (args[0] == "api")
        {
            bool detail = Array.IndexOf(args, Issues + "/37") >= 0;
            if (!detail && !Array.Exists(args, arg => arg.StartsWith(Issues + "?"))) return 1;

            // Keep the list snapshot stale for the late removal, so a concurrent
            // reconciliation cannot accidentally satisfy the pre-post check.
            bool removed = File.Exists("unlabelled") || (detail && File.Exists("after_run"));
            string labels = removed ? "[]" : File.Exists("labels.json") ? File.ReadAllText("labels.json") : "[\"symphony\"]";
            string issue = "{\"id\":101,\"number\":37,\"title\":\"Offline test\",\"state\":\"open\",\"labels\":" + labels + "}";
            if (detail)
            {
                bool paused = File.Exists("pause-get");
                File.WriteAllText("refreshed.json", issue);
                if (paused && !System.Threading.SpinWait.SpinUntil(() => !File.Exists("pause-get"), 15000))
                    return 1;
            }
            WriteUtf8(detail ? issue : "[[" + issue + "]]");
            return 0;
        }
        if (args.Length >= 2 && args[0] == "issue" && args[1] == "comment")
        {
            // Count every invocation, including a duplicate that would fail File.Copy.
            File.AppendAllText("body-path", (args.Length == 7 ? args[6] : "") + Environment.NewLine);
            if (args.Length != 7 || args[2] != "37" || args[3] != "--repo" || args[4] != Repo ||
                args[5] != "--body-file") return 1;
            File.Copy(args[6], "comment");
            return 0;
        }
        int repo = Array.IndexOf(args, "--repo");
        if (repo < 0 || repo != Array.LastIndexOf(args, "--repo") || repo + 1 >= args.Length ||
            !String.Equals(args[repo + 1], Repo, StringComparison.OrdinalIgnoreCase)) return 1;
        string root = Environment.GetEnvironmentVariable("SYMPHONY_WORKFLOW_DIR");
        string operation = args[0] + " " + args[1];
        File.AppendAllText(Path.Combine(root, "calls"), operation + Environment.NewLine);
        switch (operation)
        {
            case "issue view":
                WriteUtf8(File.ReadAllText(Path.Combine(root, "issue.json")));
                return 0;
            case "pr list":
                if (Array.IndexOf(args, "--base") >= 0 || Array.IndexOf(args, "codex/issue-37") < 0 ||
                    !Array.Exists(args, arg => arg.Contains("baseRefName"))) return 2;
                WriteUtf8("[]");
                return 0;
            case "pr create":
                int baseIndex = Array.IndexOf(args, "--base");
                if (baseIndex < 0 || baseIndex + 1 >= args.Length || args[baseIndex + 1] != "r\u00e9lease/stable") return 2;
                if (Array.IndexOf(args, "--draft") < 0 || Array.IndexOf(args, "codex/issue-37") < 0 ||
                    Array.IndexOf(args, "Fix issue") < 0 || !File.Exists(args[args.Length - 1])) return 2;
                if (Environment.GetEnvironmentVariable("MOCK_RUN") == "push") return 3;
                WriteUtf8("https://github.com/Acme/Lib.V2/pull/999");
                return 0;
            default:
                return 1;
        }
    }
}
