/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

// The person's default agent as a place to have the summary written, through `orbylis-agent`'s generic ask command.
// Using it sends the notifications to the agent's vendor, so it is only for the one the person agreed to in Settings.
public class Notifications.AgentModel : Object {
    // The summary-model setting holds this and the agent's id once the person has agreed to it
    public const string PREFIX = "agent:";

    public string id { get; construct; }
    public string name { get; construct; }

    public AgentModel (string id, string name) {
        Object (id: id, name: name);
    }

    private static string program () {
        return Environment.get_variable ("NOTIFICATIONS_AGENT_COMMAND") ?? "orbylis-agent";
    }

    private static async string run (string[] argv, string? input, Cancellable cancel) throws Error {
        var child = new Subprocess.newv (argv, STDIN_PIPE | STDOUT_PIPE | STDERR_SILENCE);
        var stop = cancel.connect (() => child.force_exit ());
        try {
            string? output;
            yield child.communicate_utf8_async (input, cancel, out output, null);
            if (!child.get_successful ()) {
                throw new IOError.FAILED ("%s did not answer", argv[0]);
            }
            return output ?? "";
        } finally {
            // Not from inside the handler, which would deadlock
            if (!cancel.is_cancelled ()) {
                cancel.disconnect (stop);
            }
        }
    }

    // The default agent, when it is the one agreed to and can be asked; null otherwise
    public static async AgentModel? find (string agreed_id, Cancellable cancel) {
        try {
            var output = yield run ({ program (), "--ask-info" }, null, cancel);
            var parser = new Json.Parser ();
            parser.load_from_data (output);
            var info = parser.get_root ().get_object ();
            if (info.get_string_member ("id") != agreed_id || !info.get_boolean_member ("available")) {
                return null;
            }
            return new AgentModel (agreed_id, info.get_string_member ("name"));
        } catch (Error e) {
            debug ("No agent: %s", e.message);
            return null;
        }
    }

    public async string ask (string system, string prompt, Cancellable cancel) throws Error {
        var request = new Json.Builder ();
        request.begin_object ();
        request.set_member_name ("system").add_string_value (system);
        request.set_member_name ("prompt").add_string_value (prompt);
        request.end_object ();
        var answer = yield run ({ program (), "--ask", "--agent", id }, Json.to_string (request.get_root (), false), cancel);
        if (answer.strip () == "") {
            throw new IOError.FAILED ("%s gave an empty answer", name);
        }
        return answer;
    }
}
