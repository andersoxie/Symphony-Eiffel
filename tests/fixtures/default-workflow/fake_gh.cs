// Stand-in for the tracker process. The host hooks mock their own gh commands.
using System;
using System.IO;

public static class FakeGitHub
{
    const string Repo = "github.com/andersoxie/symphony-eiffel";
    const string Issues = "/repos/andersoxie/symphony-eiffel/issues";

    public static int Main(string[] args)
    {
        if (args[0] == "api")
        {
            bool detail = Array.IndexOf(args, Issues + "/37") >= 0;
            if (!detail && !Array.Exists(args, arg => arg.StartsWith(Issues + "?"))) return 1;

            // Keep the list snapshot stale for the late removal, so a concurrent
            // reconciliation cannot accidentally satisfy the pre-post check.
            bool removed = File.Exists("unlabelled") || (detail && File.Exists("after_run"));
            string labels = removed ? "[]" : "[\"symphony\"]";
            string issue = "{\"id\":101,\"number\":37,\"title\":\"Offline test\",\"state\":\"open\",\"labels\":" + labels + "}";
            if (detail) File.WriteAllText("refreshed.json", issue);
            Console.WriteLine(detail ? issue : "[[" + issue + "]]");
            return 0;
        }
        if (args.Length == 7 && args[0] == "issue" && args[1] == "comment" &&
            args[2] == "37" && args[3] == "--repo" && args[4] == Repo && args[5] == "--body-file")
        {
            File.WriteAllText("body-path", args[6]);
            File.Copy(args[6], "comment");
            return 0;
        }
        return 1;
    }
}
