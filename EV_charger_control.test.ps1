$ErrorActionPreference = 'Stop'

# ============================================================================
# Home Assistant YAML + Jinja2 Test Harness (runs real YAML files from disk)
# ============================================================================

Add-Type -Language CSharp @"
using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

public static class MiniYaml {
    private class Line {
        public int Num;
        public int Indent;
        public string Text;
        public string Raw;
    }

    public static object ParseFile(string path) {
        var rawLines = File.ReadAllLines(path, Encoding.UTF8);
        var lines = new List<Line>();
        for (int i = 0; i < rawLines.Length; i++) {
            string raw = rawLines[i].TrimEnd('\r');
            int indent = 0;
            while (indent < raw.Length && raw[indent] == ' ') indent++;
            string trimmed = raw.Substring(indent);
            if (trimmed.Length == 0 || trimmed.StartsWith("#")) continue;
            lines.Add(new Line { Num = i + 1, Indent = indent, Text = trimmed, Raw = raw });
        }
        int idx = 0;
        return ParseNode(lines, ref idx, lines.Count > 0 ? lines[0].Indent : 0);
    }

    private static object ParseNode(List<Line> lines, ref int idx, int indent) {
        if (idx >= lines.Count) return null;
        if (lines[idx].Text.StartsWith("- ") || lines[idx].Text == "-") {
            return ParseList(lines, ref idx, indent);
        }
        return ParseDict(lines, ref idx, indent);
    }

    private static List<object> ParseList(List<Line> lines, ref int idx, int indent) {
        var list = new List<object>();
        while (idx < lines.Count && lines[idx].Indent == indent &&
               (lines[idx].Text.StartsWith("- ") || lines[idx].Text == "-")) {
            var line = lines[idx];
            string rest = line.Text.Length > 2 ? line.Text.Substring(2) : "";
            int itemIndent = indent + 2;
            idx++;
            string k, v;
            if (rest == "") {
                if (idx < lines.Count && lines[idx].Indent > indent) {
                    list.Add(ParseNode(lines, ref idx, lines[idx].Indent));
                } else {
                    list.Add(null);
                }
            } else if (IsKeyValue(rest, out k, out v)) {
                var dict = new Dictionary<string, object>();
                AssignKeyValue(dict, k, v, lines, ref idx, itemIndent);
                while (idx < lines.Count && lines[idx].Indent == itemIndent &&
                       !(lines[idx].Text.StartsWith("- ") || lines[idx].Text == "-")) {
                    string k2, v2;
                    if (!IsKeyValue(lines[idx].Text, out k2, out v2))
                        throw new Exception("YAML parse error at line " + lines[idx].Num + ": " + lines[idx].Text);
                    idx++;
                    AssignKeyValue(dict, k2, v2, lines, ref idx, itemIndent);
                }
                list.Add(dict);
            } else {
                list.Add(ParseScalar(rest));
            }
        }
        return list;
    }

    private static Dictionary<string, object> ParseDict(List<Line> lines, ref int idx, int indent) {
        var dict = new Dictionary<string, object>();
        while (idx < lines.Count && lines[idx].Indent == indent) {
            var line = lines[idx];
            if (line.Text.StartsWith("- ") || line.Text == "-") break;
            string k, v;
            if (!IsKeyValue(line.Text, out k, out v))
                throw new Exception("YAML parse error at line " + line.Num + ": " + line.Text);
            idx++;
            AssignKeyValue(dict, k, v, lines, ref idx, indent);
        }
        return dict;
    }

    private static void AssignKeyValue(Dictionary<string, object> dict, string key, string val, List<Line> lines, ref int idx, int parentIndent) {
        if (dict.ContainsKey(key))
            throw new Exception("Duplicate YAML key '" + key + "' near line " + (idx > 0 ? lines[idx - 1].Num : 0));
        if (val == ">" || val == ">-" || val == "|" || val == "|-") {
            bool folded = val.StartsWith(">");
            var sb = new List<string>();
            int blockIndent = -1;
            while (idx < lines.Count && lines[idx].Indent > parentIndent) {
                if (blockIndent < 0) blockIndent = lines[idx].Indent;
                string content = lines[idx].Raw.Length >= blockIndent ? lines[idx].Raw.Substring(blockIndent) : lines[idx].Text;
                sb.Add(content);
                idx++;
            }
            dict[key] = folded ? string.Join(" ", sb) : string.Join("\n", sb);
        } else if (val == "") {
            if (idx < lines.Count && lines[idx].Indent > parentIndent) {
                dict[key] = ParseNode(lines, ref idx, lines[idx].Indent);
            } else {
                dict[key] = null;
            }
        } else if (val == "{}") {
            dict[key] = new Dictionary<string, object>();
        } else if (val == "[]") {
            dict[key] = new List<object>();
        } else {
            dict[key] = ParseScalar(val);
        }
    }

    private static bool IsKeyValue(string text, out string key, out string val) {
        key = null; val = null;
        bool inSingle = false, inDouble = false;
        for (int i = 0; i < text.Length; i++) {
            char c = text[i];
            if (c == '\'' && !inDouble) inSingle = !inSingle;
            else if (c == '"' && !inSingle) inDouble = !inDouble;
            else if (c == ':' && !inSingle && !inDouble) {
                if (i == text.Length - 1 || text[i + 1] == ' ') {
                    key = text.Substring(0, i).Trim();
                    val = i < text.Length - 1 ? text.Substring(i + 1).Trim() : "";
                    return true;
                }
            }
        }
        return false;
    }

    private static object ParseScalar(string s) {
        if (s.Length >= 2 && s.StartsWith("'") && s.EndsWith("'")) {
            return s.Substring(1, s.Length - 2).Replace("''", "'");
        }
        if (s.Length >= 2 && s.StartsWith("\"") && s.EndsWith("\"")) {
            return s.Substring(1, s.Length - 2);
        }
        if (s == "true" || s == "True") return true;
        if (s == "false" || s == "False") return false;
        if (s == "null" || s == "~") return null;
        long l;
        if (long.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out l)) return l;
        double d;
        if (double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
        return s;
    }
}

public class JinjaEnv {
    public Dictionary<string, string> States = new Dictionary<string, string>();
    public Dictionary<string, object> Vars = new Dictionary<string, object>();

    public void SetTrigger(string id, string toState) {
        var trig = new Dictionary<string, object>();
        trig["id"] = id;
        if (toState != null) {
            var toObj = new Dictionary<string, object>();
            toObj["state"] = toState;
            trig["to_state"] = toObj;
        }
        Vars["trigger"] = trig;
    }

    public object Render(object rawVal) {
        if (rawVal == null) return null;
        string s = rawVal as string;
        if (s == null) return rawVal;
        if (!s.Contains("{{") && !s.Contains("{%")) return s;

        string trimmed = s.Trim();
        // Pure single expression {{ expr }} -> return typed value
        if (trimmed.StartsWith("{{") && trimmed.EndsWith("}}") &&
            trimmed.IndexOf("{{", 2) < 0 && trimmed.IndexOf("{%") < 0) {
            return EvalExpr(trimmed.Substring(2, trimmed.Length - 4).Trim());
        }

        // Mixed or statement block ({% if ... %} ... {% endif %})
        return RenderBlock(s);
    }

    private string RenderBlock(string tpl) {
        var ifMatch = Regex.Match(tpl, @"^\s*\{%\s*if\s+(.*?)\s*%\}(.*?)\{%\s*else\s*%\}(.*?)\{%\s*endif\s*%\}\s*$", RegexOptions.Singleline);
        if (ifMatch.Success) {
            bool cond = ToBool(EvalExpr(ifMatch.Groups[1].Value.Trim()));
            string branch = cond ? ifMatch.Groups[2].Value : ifMatch.Groups[3].Value;
            object res = Render(branch.Trim());
            return res == null ? "" : Convert.ToString(res, CultureInfo.InvariantCulture);
        }
        return Regex.Replace(tpl, @"\{\{(.*?)\}\}", m => {
            object v = EvalExpr(m.Groups[1].Value.Trim());
            return v == null ? "" : Convert.ToString(v, CultureInfo.InvariantCulture);
        }, RegexOptions.Singleline);
    }

    public object EvalExpr(string expr) {
        var tokens = Tokenize(expr);
        int pos = 0;
        var val = ParseTernary(tokens, ref pos);
        if (pos < tokens.Count) throw new Exception("Unexpected token '" + tokens[pos] + "' in expression: " + expr);
        return val;
    }

    private object ParseTernary(List<string> t, ref int p, bool eval = true) {
        var trueVal = ParseOr(t, ref p, eval);
        if (p < t.Count && t[p] == "if") {
            p++;
            var cond = ParseOr(t, ref p, eval);
            bool condBool = eval && ToBool(cond);
            object falseVal = null;
            if (p < t.Count && t[p] == "else") {
                p++;
                falseVal = ParseTernary(t, ref p, eval && !condBool);
            }
            return eval ? (condBool ? trueVal : falseVal) : null;
        }
        return trueVal;
    }

    private List<string> Tokenize(string expr) {
        var list = new List<string>();
        int i = 0;
        while (i < expr.Length) {
            if (char.IsWhiteSpace(expr[i])) { i++; continue; }
            if (expr[i] == '\'' || expr[i] == '"') {
                char q = expr[i++];
                var sb = new StringBuilder();
                sb.Append(q);
                while (i < expr.Length && expr[i] != q) {
                    if (expr[i] == '\\' && i + 1 < expr.Length) { sb.Append(expr[i + 1]); i += 2; }
                    else sb.Append(expr[i++]);
                }
                if (i >= expr.Length) throw new Exception("Unterminated string in: " + expr);
                sb.Append(q); i++;
                list.Add(sb.ToString());
                continue;
            }
            if (i + 1 < expr.Length) {
                string two = expr.Substring(i, 2);
                if (two == "==" || two == "!=" || two == "<=" || two == ">=") {
                    list.Add(two); i += 2; continue;
                }
            }
            if ("()[]|,+-*/.<>~".IndexOf(expr[i]) >= 0) {
                list.Add(expr[i].ToString()); i++; continue;
            }
            if (char.IsDigit(expr[i])) {
                int start = i;
                while (i < expr.Length && (char.IsDigit(expr[i]) || expr[i] == '.')) i++;
                list.Add(expr.Substring(start, i - start));
                continue;
            }
            if (char.IsLetter(expr[i]) || expr[i] == '_') {
                int start = i;
                while (i < expr.Length && (char.IsLetterOrDigit(expr[i]) || expr[i] == '_')) i++;
                list.Add(expr.Substring(start, i - start));
                continue;
            }
            throw new Exception("Unexpected char '" + expr[i] + "' in: " + expr);
        }
        return list;
    }

    private object ParseOr(List<string> t, ref int p, bool eval = true) {
        var left = ParseAnd(t, ref p, eval);
        while (p < t.Count && t[p] == "or") {
            p++;
            bool leftBool = eval && ToBool(left);
            var right = ParseAnd(t, ref p, eval && !leftBool);
            if (eval) left = leftBool || ToBool(right);
        }
        return left;
    }

    private object ParseAnd(List<string> t, ref int p, bool eval = true) {
        var left = ParseNot(t, ref p, eval);
        while (p < t.Count && t[p] == "and") {
            p++;
            bool leftBool = eval && ToBool(left);
            var right = ParseNot(t, ref p, eval && leftBool);
            if (eval) left = leftBool && ToBool(right);
        }
        return left;
    }

    private object ParseNot(List<string> t, ref int p, bool eval = true) {
        if (p < t.Count && t[p] == "not") {
            p++;
            var v = ParseNot(t, ref p, eval);
            return eval ? (object)(!ToBool(v)) : null;
        }
        return ParseCompare(t, ref p, eval);
    }

    private object ParseCompare(List<string> t, ref int p, bool eval = true) {
        var left = ParseAddSub(t, ref p, eval);
        if (p < t.Count) {
            if (t[p] == "==" || t[p] == "!=" || t[p] == "<" || t[p] == ">" || t[p] == "<=" || t[p] == ">=") {
                string op = t[p++];
                var right = ParseAddSub(t, ref p, eval);
                return eval ? (object)Compare(left, op, right) : null;
            }
            if (t[p] == "in") {
                p++;
                var right = ParseAddSub(t, ref p, eval);
                return eval ? (object)Contains(right, left) : null;
            }
            if (t[p] == "not" && p + 1 < t.Count && t[p + 1] == "in") {
                p += 2;
                var right = ParseAddSub(t, ref p, eval);
                return eval ? (object)(!Contains(right, left)) : null;
            }
            if (t[p] == "is" && p + 1 < t.Count && t[p + 1] == "string") {
                p += 2;
                return eval ? (object)(left is string) : null;
            }
        }
        return left;
    }

    private object ParseAddSub(List<string> t, ref int p, bool eval = true) {
        var left = ParseMulDiv(t, ref p, eval);
        while (p < t.Count && (t[p] == "+" || t[p] == "-" || t[p] == "~")) {
            string op = t[p++];
            var right = ParseMulDiv(t, ref p, eval);
            if (eval) {
                if (op == "~") {
                    left = Convert.ToString(left, CultureInfo.InvariantCulture) + Convert.ToString(right, CultureInfo.InvariantCulture);
                } else {
                    double l = ToDouble(left), r = ToDouble(right);
                    left = op == "+" ? l + r : l - r;
                }
            }
        }
        return left;
    }

    private object ParseMulDiv(List<string> t, ref int p, bool eval = true) {
        var left = ParseUnary(t, ref p, eval);
        while (p < t.Count && (t[p] == "*" || t[p] == "/")) {
            string op = t[p++];
            var right = ParseUnary(t, ref p, eval);
            if (eval) {
                double l = ToDouble(left), r = ToDouble(right);
                left = op == "*" ? l * r : l / r;
            }
        }
        return left;
    }

    private object ParseUnary(List<string> t, ref int p, bool eval = true) {
        if (p < t.Count && t[p] == "-") {
            p++;
            var v = ParseUnary(t, ref p, eval);
            return eval ? (object)(-ToDouble(v)) : null;
        }
        return ParseFilter(t, ref p, eval);
    }

    private object ParseFilter(List<string> t, ref int p, bool eval = true) {
        var val = ParsePostfix(t, ref p, eval);
        while (p < t.Count && t[p] == "|") {
            p++;
            string fname = t[p++];
            var args = new List<object>();
            if (p < t.Count && t[p] == "(") {
                p++;
                while (p < t.Count && t[p] != ")") {
                    args.Add(ParseOr(t, ref p, eval));
                    if (p < t.Count && t[p] == ",") p++;
                }
                p++; // ')'
            }
            if (eval) val = ApplyFilter(val, fname, args);
        }
        return val;
    }

    private object ParsePostfix(List<string> t, ref int p, bool eval = true) {
        var val = ParsePrimary(t, ref p, eval);
        while (p < t.Count && t[p] == ".") {
            p++;
            string attr = t[p++];
            if (p < t.Count && t[p] == "(") {
                p++;
                var args = new List<object>();
                while (p < t.Count && t[p] != ")") {
                    args.Add(ParseOr(t, ref p, eval));
                    if (p < t.Count && t[p] == ",") p++;
                }
                p++;
                if (eval) {
                    if (attr == "startswith" && val is string && args.Count == 1) {
                        val = ((string)val).StartsWith(Convert.ToString(args[0]));
                    } else {
                        throw new Exception("Unsupported method: " + attr);
                    }
                }
            } else if (eval) {
                var dict = val as Dictionary<string, object>;
                if (dict != null && dict.ContainsKey(attr)) val = dict[attr];
                else val = null;
            }
        }
        return val;
    }

    private object ParsePrimary(List<string> t, ref int p, bool eval = true) {
        string tok = t[p++];
        if (tok == "(") {
            var v = ParseOr(t, ref p, eval);
            if (t[p] != ")") throw new Exception("Expected ')'");
            p++;
            return v;
        }
        if (tok == "[") {
            var list = new List<object>();
            while (p < t.Count && t[p] != "]") {
                list.Add(ParseOr(t, ref p, eval));
                if (p < t.Count && t[p] == ",") p++;
            }
            p++;
            return list;
        }
        if ((tok.StartsWith("'") && tok.EndsWith("'")) || (tok.StartsWith("\"") && tok.EndsWith("\""))) {
            return tok.Substring(1, tok.Length - 2);
        }
        if (tok == "None") return null;
        if (tok == "True" || tok == "true") return true;
        if (tok == "False" || tok == "false") return false;
        long l;
        if (long.TryParse(tok, NumberStyles.Integer, CultureInfo.InvariantCulture, out l)) return l;
        double d;
        if (double.TryParse(tok, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;

        // Function call
        if (p < t.Count && t[p] == "(") {
            p++;
            var args = new List<object>();
            while (p < t.Count && t[p] != ")") {
                args.Add(ParseOr(t, ref p, eval));
                if (p < t.Count && t[p] == ",") p++;
            }
            p++;
            if (!eval) return null;
            if (tok == "states") {
                string eid = Convert.ToString(args[0]);
                return States.ContainsKey(eid) ? States[eid] : "unknown";
            }
            if (tok == "is_state") {
                string eid = Convert.ToString(args[0]);
                string expected = Convert.ToString(args[1]);
                string actual = States.ContainsKey(eid) ? States[eid] : "unknown";
                return actual == expected;
            }
            throw new Exception("Unknown function: " + tok);
        }

        if (!eval) return null;
        if (Vars.ContainsKey(tok)) return Vars[tok];
        throw new Exception("Undefined variable: " + tok);
    }

    private object ApplyFilter(object val, string name, List<object> args) {
        switch (name) {
            case "float":
                double d;
                if (TryParseDouble(val, out d)) return d;
                if (args.Count > 0) return ToDouble(args[0]);
                throw new Exception("Cannot convert '" + val + "' to float without default");
            case "int":
                if (val is long) return (long)val;
                if (val is int) return (long)(int)val;
                if (val is double) return (long)(double)val;
                long lp;
                if (val is string && long.TryParse(((string)val).Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out lp)) return lp;
                if (args.Count > 0) return (long)ToDouble(args[0]);
                throw new Exception("Cannot convert '" + val + "' to int without default");
            case "round":
                int digits = args.Count > 0 ? (int)ToDouble(args[0]) : 0;
                return Math.Round(ToDouble(val), digits, MidpointRounding.ToEven);
            case "min":
                var lmin = (List<object>)val;
                return lmin.Select(ToDouble).Min();
            case "max":
                var lmax = (List<object>)val;
                return lmax.Select(ToDouble).Max();
            default:
                throw new Exception("Unknown filter: " + name);
        }
    }

    private bool TryParseDouble(object val, out double d) {
        if (val is double) { d = (double)val; return true; }
        if (val is long) { d = (long)val; return true; }
        if (val is int) { d = (int)val; return true; }
        if (val is string && double.TryParse(((string)val).Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return true;
        d = 0; return false;
    }

    private double ToDouble(object val) {
        double d;
        if (TryParseDouble(val, out d)) return d;
        throw new Exception("Expected number, got: " + val);
    }

    public static bool ToBool(object val) {
        if (val == null) return false;
        if (val is bool) return (bool)val;
        if (val is string) { string s = (string)val; return s.Length > 0 && s != "False" && s != "false"; }
        if (val is long) return (long)val != 0;
        if (val is double) return (double)val != 0;
        return true;
    }

    private bool Compare(object l, string op, object r) {
        if (op == "==" || op == "!=") {
            bool eq;
            double dl, dr;
            if (l == null && r == null) eq = true;
            else if (l == null || r == null) eq = false;
            else if (TryParseDouble(l, out dl) && TryParseDouble(r, out dr) && !(l is string) && !(r is string))
                eq = Math.Abs(dl - dr) < 1e-9;
            else eq = Convert.ToString(l, CultureInfo.InvariantCulture) == Convert.ToString(r, CultureInfo.InvariantCulture);
            return op == "==" ? eq : !eq;
        }
        double a = ToDouble(l), b = ToDouble(r);
        switch (op) {
            case "<": return a < b;
            case ">": return a > b;
            case "<=": return a <= b;
            case ">=": return a >= b;
            default: throw new Exception("Unknown op: " + op);
        }
    }

    private bool Contains(object container, object item) {
        var list = container as List<object>;
        if (list != null) {
            foreach (var x in list) {
                if (x == null && item == null) return true;
                if (x != null && item != null && Convert.ToString(x) == Convert.ToString(item)) return true;
            }
            return false;
        }
        throw new Exception("Not a list for 'in'");
    }
}
"@

# Load all 3 actual YAML files from workspace
$ws = $PSScriptRoot
$autoYaml = [MiniYaml]::ParseFile("$ws\EV_charger_control.yaml")
$solarScriptYaml = [MiniYaml]::ParseFile("$ws\script_set_ev_charger_current_from_solar.yaml")
$maxCurrScriptYaml = [MiniYaml]::ParseFile("$ws\script_set_ev_charger_max_current.yaml")

$scriptsMap = @{
    "script.set_ev_charger_current_from_solar_stable" = $solarScriptYaml
    "script.set_ev_charger_max_current"               = $maxCurrScriptYaml
}

# ============================================================================
# Home Assistant Execution Engine
# ============================================================================

function Eval-Conditions($conds, $env) {
    foreach ($c in $conds) {
        $ctype = $c["condition"]
        if ($ctype -eq "trigger") {
            $trigId = $env.Vars["trigger"]["id"]
            $allowed = $c["id"]
            if ($allowed -is [System.Collections.Generic.List[object]]) {
                if (-not ($allowed -contains $trigId)) { return $false }
            } else {
                if ($trigId -ne $allowed) { return $false }
            }
        } elseif ($ctype -eq "template") {
            $res = $env.Render($c["value_template"])
            if (-not [JinjaEnv]::ToBool($res)) { return $false }
        } elseif ($ctype -eq "state") {
            $eid = $c["entity_id"]
            $actual = if ($env.States.ContainsKey($eid)) { $env.States[$eid] } else { "unknown" }
            if ($actual -ne $c["state"]) { return $false }
        } else {
            throw "Unsupported condition type: $ctype"
        }
    }
    return $true
}

function Run-Sequence($seq, $env, $calls, $onDelay) {
    foreach ($step in $seq) {
        if ($step.ContainsKey("condition")) {
            if (-not (Eval-Conditions @($step) $env)) { return }
        } elseif ($step.ContainsKey("delay")) {
            $calls.Add([pscustomobject]@{ Action = "delay"; Data = @{ duration = $step["delay"] } })
            if ($null -ne $onDelay) { & $onDelay $env }
        } elseif ($step.ContainsKey("variables")) {
            foreach ($kv in $step["variables"].GetEnumerator()) {
                $env.Vars[$kv.Key] = $env.Render($kv.Value)
            }
        } elseif ($step.ContainsKey("choose")) {
            $matched = $false
            foreach ($opt in $step["choose"]) {
                if (Eval-Conditions $opt["conditions"] $env) {
                    Run-Sequence $opt["sequence"] $env $calls $onDelay
                    $matched = $true
                    break
                }
            }
            if (-not $matched -and $step.ContainsKey("default")) {
                Run-Sequence $step["default"] $env $calls $onDelay
            }
        } elseif ($step.ContainsKey("if")) {
            if (Eval-Conditions $step["if"] $env) {
                Run-Sequence $step["then"] $env $calls $onDelay
            } elseif ($step.ContainsKey("else")) {
                Run-Sequence $step["else"] $env $calls $onDelay
            }
        } elseif ($step.ContainsKey("action")) {
            $act = $step["action"]
            $renderedData = @{}
            if ($step.ContainsKey("data") -and $null -ne $step["data"]) {
                foreach ($kv in $step["data"].GetEnumerator()) {
                    $renderedData[$kv.Key] = $env.Render($kv.Value)
                }
            }
            $renderedTarget = @{}
            if ($step.ContainsKey("target") -and $null -ne $step["target"]) {
                foreach ($kv in $step["target"].GetEnumerator()) {
                    $renderedTarget[$kv.Key] = $env.Render($kv.Value)
                }
            }

            if ($act -eq "input_boolean.turn_on") {
                $env.States[$renderedTarget["entity_id"]] = "on"
            } elseif ($act -eq "input_boolean.turn_off") {
                $env.States[$renderedTarget["entity_id"]] = "off"
            } elseif ($act -eq "input_number.set_value") {
                $env.States[$renderedTarget["entity_id"]] = [string]$renderedData["value"]
            } elseif ($act -eq "input_text.set_value") {
                $valStr = [string]$renderedData["value"]
                if ($valStr.Length -gt 100) {
                    throw "input_text.ev_charger_last_action exceeded 100 chars ($($valStr.Length)): $valStr"
                }
                $env.States[$renderedTarget["entity_id"]] = $valStr
            } elseif ($act -eq "beny_wifi.start_charging" -or $act -eq "beny_wifi.stop_charging") {
                if ([string]::IsNullOrWhiteSpace([string]$renderedData["device_id"])) {
                    throw "$act called with empty device_id!"
                }
            } elseif ($act -eq "beny_wifi.set_max_current") {
                if ([string]::IsNullOrWhiteSpace([string]$renderedData["device_id"])) {
                    throw "$act called with empty device_id!"
                }
                $mc = $renderedData["max_current"]
                if (-not ($mc -is [long] -or $mc -is [int])) {
                    throw "beny_wifi.set_max_current max_current must be int, got $($mc.GetType().Name): $mc"
                }
                if ($mc -lt 6 -or $mc -gt 32) {
                    throw "beny_wifi.set_max_current out of 6..32 range: $mc"
                }
                $env.States["sensor.230211289_max_current"] = [string]$mc
            }

            $calls.Add([pscustomobject]@{ Action = $act; Target = $renderedTarget; Data = $renderedData })

            # Execute referenced scripts recursively using their real YAML definitions
            if ($act.StartsWith("script.")) {
                if (-not $scriptsMap.ContainsKey($act)) {
                    throw "Referenced script does not exist: $act"
                }
                Run-Script $scriptsMap[$act] $env.States $renderedData $calls $onDelay
            }
        }
    }
}

function Run-Script($scriptYaml, $states, $inputVars, $calls, $onDelay) {
    $sEnv = New-Object JinjaEnv
    $sEnv.States = $states
    if ($scriptYaml.ContainsKey("variables") -and $null -ne $scriptYaml["variables"]) {
        foreach ($kv in $scriptYaml["variables"].GetEnumerator()) {
            $sEnv.Vars[$kv.Key] = $sEnv.Render($kv.Value)
        }
    }
    foreach ($kv in $inputVars.GetEnumerator()) {
        $sEnv.Vars[$kv.Key] = $kv.Value
    }
    Run-Sequence $scriptYaml["sequence"] $sEnv $calls $onDelay
}

function Run-Automation($triggerId, $stateOverrides, $modeToState = $null, $onDelay = $null) {
    $env = New-Object JinjaEnv
    $defaults = @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.230211289_max_current"   = "16"
        "sensor.230211289_power"         = "0"
        "sensor.solar_export_average"    = "0"
        "sensor.import_tariff_rate"      = "0.30"
        "input_boolean.ev_solar_enable"  = "on"
        "input_boolean.ev_tariff_enable" = "on"
        "input_boolean.ev_solar_ready"      = "off"
        "input_text.ev_charger_last_action" = ""
        "sensor.ev_charger_energy"          = "4980.5"
        "input_number.ev_tariff_kwh_limit"  = "0"
        "input_number.ev_tariff_start_kwh"  = "0"
    }
    foreach ($k in $defaults.Keys) { $env.States[$k] = $defaults[$k] }
    foreach ($k in $stateOverrides.Keys) { $env.States[$k] = [string]$stateOverrides[$k] }

    $env.SetTrigger($triggerId, $modeToState)

    foreach ($kv in $autoYaml["variables"].GetEnumerator()) {
        $env.Vars[$kv.Key] = $env.Render($kv.Value)
    }

    $calls = New-Object System.Collections.Generic.List[object]
    Run-Sequence $autoYaml["actions"] $env $calls $onDelay
    return [pscustomobject]@{ States = $env.States; Calls = $calls }
}

# ============================================================================
# Test Runner Helpers
# ============================================================================

$passed = 0
$failed = 0
$failures = New-Object System.Collections.Generic.List[string]

function Assert-Test($name, [scriptblock]$body) {
    try {
        & $body
        Write-Host "[PASS] $name"
        $script:passed++
    } catch {
        Write-Host "[FAIL] $name :: $($_.Exception.Message)"
        $script:failures.Add("$name :: $($_.Exception.Message)")
        $script:failed++
    }
}

function Assert-Eq($actual, $expected, $msg) {
    if ($actual -ne $expected) { throw "$msg (expected '$expected', got '$actual')" }
}

function Has-Action($res, $actionName) {
    return @($res.Calls | Where-Object { $_.Action -eq $actionName }).Count -gt 0
}

function Get-Action($res, $actionName) {
    return @($res.Calls | Where-Object { $_.Action -eq $actionName })
}

# ============================================================================
# TEST SUITE (35 cases across all 3 YAML files)
# ============================================================================

# --- 0. Static & Structural Checks ---
Assert-Test "S1: All 3 YAML files parse cleanly and reference valid scripts" {
    Assert-Eq $autoYaml["mode"] "restart" "Automation mode"
    Assert-Eq $autoYaml["variables"]["charger_device_id"] "88c49aafe0e72ff92ca85a4f0657a018" "charger_device_id variable"
    $rawAuto = Get-Content "$ws\EV_charger_control.yaml" -Raw
    $scriptRefs = [regex]::Matches($rawAuto, "action:\s*(script\.[a-zA-Z0-9_]+)") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    foreach ($sr in $scriptRefs) {
        if (-not $scriptsMap.ContainsKey($sr)) { throw "Missing referenced script: $sr" }
    }
    $rawSolar = Get-Content "$ws\script_set_ev_charger_current_from_solar.yaml" -Raw
    $solarRefs = [regex]::Matches($rawSolar, "action:\s*(script\.[a-zA-Z0-9_]+)") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    foreach ($sr in $solarRefs) {
        if (-not $scriptsMap.ContainsKey($sr)) { throw "Missing referenced script in solar script: $sr" }
    }
}

Assert-Test "S2: Tariff trigger boundary (0.12) matches tariff_start (<0.1201) and tariff <= 0.12" {
    $tStart = $autoYaml["triggers"] | Where-Object { $_["id"] -eq "tariff_start" }
    $tStop  = $autoYaml["triggers"] | Where-Object { $_["id"] -eq "tariff_stop" }
    if (-not (0.12 -lt [double]$tStart["below"])) { throw "0.12 would not trigger tariff_start" }
    if (0.12 -gt [double]$tStop["above"]) { throw "0.12 would erroneously trigger tariff_stop" }
    if (-not (0.121 -gt [double]$tStop["above"])) { throw "0.121 would not trigger tariff_stop" }
}

# --- 1. Telemetry Safety ---
Assert-Test "T1: telemetry_lost while charging in Solar mode resets ev_solar_ready and stops charging" {
    $r = Run-Automation "telemetry_lost" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.solar_export_average"    = "unavailable"
        "input_boolean.ev_solar_ready"   = "on"
        "sensor.import_tariff_rate"      = "0.30"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stop_charging called"
    Assert-Eq (Get-Action $r "beny_wifi.stop_charging")[0].Data["device_id"] "88c49aafe0e72ff92ca85a4f0657a018" "device_id"
}

Assert-Test "T2: telemetry_lost while 'starting' (non-tariff) stops charging" {
    $r = Run-Automation "telemetry_lost" @{
        "sensor.230211289_charger_state" = "starting"
        "sensor.solar_export_average"    = "unavailable"
        "input_boolean.ev_solar_ready"   = "on"
        "sensor.import_tariff_rate"      = "0.30"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stop_charging called in starting state"
}

Assert-Test "T3: telemetry_lost during cheap tariff resets ev_solar_ready but keeps charging" {
    $r = Run-Automation "telemetry_lost" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.solar_export_average"    = "unavailable"
        "input_boolean.ev_solar_ready"   = "on"
        "sensor.import_tariff_rate"      = "0.08"
        "input_boolean.ev_tariff_enable" = "on"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready reset"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $false "tariff charging preserved"
}

Assert-Test "T4: telemetry_lost while standby resets ev_solar_ready without stopping" {
    $r = Run-Automation "telemetry_lost" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.solar_export_average"    = "unknown"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready reset"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $false "no stop_charging on standby"
}

# --- 2. Solar Ready Latch ---
Assert-Test "T5: solar_start with valid telemetry sets ev_solar_ready ON" {
    $r = Run-Automation "solar_start" @{
        "sensor.230211289_charger_state" = "unplugged"
        "sensor.solar_export_average"    = "-1800"
        "input_boolean.ev_solar_ready"   = "off"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "on" "ev_solar_ready ON"
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $false "unplugged should not start"
}

Assert-Test "T6: solar_start with unavailable telemetry does NOT set ev_solar_ready ON" {
    $r = Run-Automation "solar_start" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.solar_export_average"    = "unavailable"
        "input_boolean.ev_solar_ready"   = "off"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready stays OFF"
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $false "no start on bad telemetry"
}

Assert-Test "T7: solar_stop turns ev_solar_ready OFF" {
    $r = Run-Automation "solar_stop" @{
        "sensor.230211289_charger_state" = "unplugged"
        "sensor.solar_export_average"    = "350"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready OFF"
}

Assert-Test "T8: solar_stop_not_charging while standby clears ev_solar_ready" {
    $r = Run-Automation "solar_stop_not_charging" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.solar_export_average"    = "-800"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready OFF"
}

Assert-Test "T9: solar_stop_not_charging while charging OR starting keeps ev_solar_ready ON" {
    foreach ($st in @("charging", "starting")) {
        $r = Run-Automation "solar_stop_not_charging" @{
            "sensor.230211289_charger_state" = $st
            "sensor.solar_export_average"    = "-800"
            "input_boolean.ev_solar_ready"   = "on"
        }
        Assert-Eq $r.States["input_boolean.ev_solar_ready"] "on" "ev_solar_ready kept ON during $st"
    }
}

# --- 3. Tariff Mode (Priority 1) ---
Assert-Test "T10: tariff_start (0.08) in standby starts charging and sets 32A" {
    $r = Run-Automation "tariff_start" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.import_tariff_rate"      = "0.08"
        "sensor.230211289_max_current"   = "10"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "start_charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 32 "set_max_current 32A"
}

Assert-Test "T11: tariff_start at exact boundary 0.12 starts charging at 32A" {
    $r = Run-Automation "tariff_start" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.import_tariff_rate"      = "0.12"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "start at 0.12"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 32 "32A at 0.12"
}

Assert-Test "T12: tariff_start while already charging in Solar mode (12A) ramps immediately to 32A" {
    $r = Run-Automation "tariff_start" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.import_tariff_rate"      = "0.08"
        "sensor.230211289_max_current"   = "12"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $false "already charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 32 "ramped to 32A"
}

Assert-Test "T13: adjust_current in Tariff mode when already at 32A sends no redundant command" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.import_tariff_rate"      = "0.08"
        "sensor.230211289_max_current"   = "32"
    }
    Assert-Eq (Has-Action $r "beny_wifi.set_max_current") $false "no redundant set_max_current"
}

Assert-Test "T14: tariff_stop hands off to Solar mode when use_solar + telemetry_ok + ev_solar_ready" {
    $r = Run-Automation "tariff_stop" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.import_tariff_rate"      = "0.30"
        "sensor.230211289_max_current"   = "32"
        "sensor.230211289_power"         = "7.68"
        "sensor.solar_export_average"    = "4800" # net +4800W import -> 7680 - 4800 = 2880W -> 12A
        "input_boolean.ev_solar_enable"  = "on"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $false "does not stop"
    Assert-Eq (Has-Action $r "script.set_ev_charger_current_from_solar_stable") $true "calls solar script"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 12 "throttled 32A -> 12A"
    # Verify log order: last_action should end with Solar-adjusted current (not overwritten by Switched message!)
    if (-not $r.States["input_text.ev_charger_last_action"].StartsWith("Solar-adjusted current:")) {
        throw "Unexpected last_action: $($r.States['input_text.ev_charger_last_action'])"
    }
}

Assert-Test "T15: tariff_stop stops charging when use_solar=off even if ev_solar_ready=on" {
    $r = Run-Automation "tariff_stop" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.import_tariff_rate"      = "0.30"
        "input_boolean.ev_solar_enable"  = "off"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stops charging"
    Assert-Eq (Has-Action $r "script.set_ev_charger_current_from_solar_stable") $false "no solar script"
}

Assert-Test "T16: tariff_stop while 'starting' and solar not ready stops charging" {
    $r = Run-Automation "tariff_stop" @{
        "sensor.230211289_charger_state" = "starting"
        "sensor.import_tariff_rate"      = "0.30"
        "input_boolean.ev_solar_ready"   = "off"
    }
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stops charging in starting state"
}

# --- 4. Solar Mode (Priority 2) & Solar Current Script ---
Assert-Test "T17: solar_start in standby starts charging and calculates 10A after 10s settle" {
    $r = Run-Automation "solar_start" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.230211289_max_current"   = "16"
        "sensor.solar_export_average"    = "-2400"
        "input_boolean.ev_solar_ready"   = "off"
    } $null {
        param($e)
        # During 10s delay, charger transitions to charging and draws 2.4kW with 0W net grid
        $e.States["sensor.230211289_charger_state"] = "charging"
        $e.States["sensor.230211289_power"] = "2.4"
        $e.States["sensor.solar_export_average"] = "0"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "on" "ev_solar_ready ON"
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "start_charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 10 "calculated 10A"
}

Assert-Test "T18: charger_ready (standby) when ev_solar_ready=on starts Solar charging" {
    $r = Run-Automation "charger_ready" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.230211289_max_current"   = "6"
        "sensor.solar_export_average"    = "-3600"
        "input_boolean.ev_solar_ready"   = "on"
    } $null {
        param($e)
        $e.States["sensor.230211289_charger_state"] = "starting"
        $e.States["sensor.230211289_power"] = "0"
        $e.States["sensor.solar_export_average"] = "-3600"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "start_charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 15 "3600W/240V = 15A even while starting"
}

Assert-Test "T19: solar_stop stops charging in charging, waiting, and starting states" {
    foreach ($st in @("charging", "waiting", "starting")) {
        $r = Run-Automation "solar_stop" @{
            "sensor.230211289_charger_state" = $st
            "sensor.solar_export_average"    = "300"
            "input_boolean.ev_solar_ready"   = "on"
        }
        Assert-Eq $r.States["input_boolean.ev_solar_ready"] "off" "ev_solar_ready OFF ($st)"
        Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stop_charging ($st)"
    }
}

Assert-Test "T20: Solar adjust_current throttles down during cloud cover (3.6kW draw, +1200W import -> 10A)" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.230211289_max_current"   = "15"
        "sensor.230211289_power"         = "3.6"
        "sensor.solar_export_average"    = "1200"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 10 "throttled to 10A"
}

Assert-Test "T21: Solar adjust_current clamps to 6A minimum when net available <= 0W" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.230211289_max_current"   = "12"
        "sensor.230211289_power"         = "1.44"
        "sensor.solar_export_average"    = "2000"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 6 "clamped to 6A"
}

Assert-Test "T22: Solar adjust_current clamps to 32A maximum on excess surplus" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.230211289_max_current"   = "20"
        "sensor.230211289_power"         = "4.8"
        "sensor.solar_export_average"    = "-5000"
        "input_boolean.ev_solar_ready"   = "on"
    }
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 32 "clamped to 32A"
}

Assert-Test "T23: Solar script aborts if charger stops/unplugs during 10s delay" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.230211289_max_current"   = "10"
        "sensor.230211289_power"         = "2.4"
        "sensor.solar_export_average"    = "-2400"
        "input_boolean.ev_solar_ready"   = "on"
    } $null {
        param($e)
        $e.States["sensor.230211289_charger_state"] = "standby"
    }
    Assert-Eq (Has-Action $r "beny_wifi.set_max_current") $false "aborted after delay when standby"
}

Assert-Test "T24: Solar script aborts if solar sensor becomes unavailable during 10s delay" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.230211289_max_current"   = "10"
        "sensor.230211289_power"         = "2.4"
        "sensor.solar_export_average"    = "-2400"
        "input_boolean.ev_solar_ready"   = "on"
    } $null {
        param($e)
        $e.States["sensor.solar_export_average"] = "unavailable"
    }
    Assert-Eq (Has-Action $r "beny_wifi.set_max_current") $false "aborted after delay on unavailable telemetry"
}

# --- 5. Mode Toggles & Manual Charging Preservation ---
Assert-Test "T25: Turning ev_solar_enable ON while ev_solar_ready=on & standby starts charging" {
    $r = Run-Automation "mode_changed" @{
        "sensor.230211289_charger_state" = "standby"
        "sensor.230211289_max_current"   = "6"
        "sensor.solar_export_average"    = "-2400"
        "input_boolean.ev_solar_enable"  = "on"
        "input_boolean.ev_tariff_enable" = "off"
        "input_boolean.ev_solar_ready"   = "on"
    } "on" {
        param($e)
        $e.States["sensor.230211289_charger_state"] = "starting"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "starts solar charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 10 "sets 10A"
}

Assert-Test "T26: Turning ev_tariff_enable OFF while charging hands off to Solar if ready" {
    $r = Run-Automation "mode_changed" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.230211289_max_current"   = "32"
        "sensor.230211289_power"         = "7.68"
        "sensor.solar_export_average"    = "5280" # 7680 - 5280 = 2400W -> 10A
        "sensor.import_tariff_rate"      = "0.08"
        "input_boolean.ev_tariff_enable" = "off"
        "input_boolean.ev_solar_enable"  = "on"
        "input_boolean.ev_solar_ready"   = "on"
    } "off"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $false "does not stop"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 10 "throttled to 10A solar"
}

Assert-Test "T27: Turning ev_tariff_enable OFF while charging stops if solar NOT ready" {
    $r = Run-Automation "mode_changed" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.import_tariff_rate"      = "0.08"
        "input_boolean.ev_tariff_enable" = "off"
        "input_boolean.ev_solar_enable"  = "on"
        "input_boolean.ev_solar_ready"   = "off"
    } "off"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stops charging"
}

Assert-Test "T28: Turning ev_solar_enable OFF while charging (tariff off) stops charging via Priority 3" {
    $r = Run-Automation "mode_changed" @{
        "sensor.230211289_charger_state" = "charging"
        "input_boolean.ev_tariff_enable" = "off"
        "input_boolean.ev_solar_enable"  = "off"
        "input_boolean.ev_solar_ready"   = "on"
    } "off"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stops charging"
}

Assert-Test "T29: Turning ev_tariff_enable ON when tariff > 0.12 does NOT stop a manual charge" {
    $r = Run-Automation "mode_changed" @{
        "sensor.230211289_charger_state" = "charging"
        "sensor.import_tariff_rate"      = "0.30"
        "input_boolean.ev_tariff_enable" = "on"
        "input_boolean.ev_solar_enable"  = "off"
    } "on"
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $false "manual charge preserved"
}

Assert-Test "T30: Periodic /5m adjust_current with both modes OFF leaves manual charge untouched" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state" = "charging"
        "input_boolean.ev_tariff_enable" = "off"
        "input_boolean.ev_solar_enable"  = "off"
    }
    Assert-Eq $r.Calls.Count 0 "no actions taken"
}

# --- 6. Direct Unit Tests for script_set_ev_charger_max_current.yaml ---
function Run-MaxCurrentScript($ampsArg, $extraStates = @{}) {
    $states = New-Object 'System.Collections.Generic.Dictionary[string,string]'
    foreach ($k in $extraStates.Keys) { $states[$k] = [string]$extraStates[$k] }
    $calls = New-Object System.Collections.Generic.List[object]
    Run-Script $maxCurrScriptYaml $states @{ amps = $ampsArg } $calls $null
    return $calls
}

Assert-Test "T31: set_ev_charger_max_current accepts direct integer (16 -> 16A)" {
    $c = Run-MaxCurrentScript 16
    Assert-Eq $c[0].Action "beny_wifi.set_max_current" "action"
    Assert-Eq $c[0].Data["max_current"] 16 "max_current"
    Assert-Eq $c[0].Data["device_id"] "88c49aafe0e72ff92ca85a4f0657a018" "device_id"
}

Assert-Test "T32: set_ev_charger_max_current handles float string ('18.6' -> 19A)" {
    $c = Run-MaxCurrentScript "18.6"
    Assert-Eq $c[0].Data["max_current"] 19 "rounded float string"
}

Assert-Test "T33: set_ev_charger_max_current clamps low (2 -> 6A) and high (45 -> 32A)" {
    Assert-Eq (Run-MaxCurrentScript 2)[0].Data["max_current"] 6 "low clamp"
    Assert-Eq (Run-MaxCurrentScript 45)[0].Data["max_current"] 32 "high clamp"
}

Assert-Test "T34: set_ev_charger_max_current reads input_number entity ('input_number.ev_amps' = '24.0' -> 24A)" {
    $c = Run-MaxCurrentScript "input_number.ev_amps" @{ "input_number.ev_amps" = "24.0" }
    Assert-Eq $c[0].Data["max_current"] 24 "input_number value"
}

Assert-Test "T35: set_ev_charger_max_current safely falls back to 6A if input_number is unavailable" {
    $c = Run-MaxCurrentScript "input_number.ev_amps" @{ "input_number.ev_amps" = "unavailable" }
    Assert-Eq $c[0].Data["max_current"] 6 "safe fallback to 6A"
}

# --- 7. Tariff kWh Limit (One-Shot with Auto-Reset) ---
Assert-Test "T36: tariff_start with ev_tariff_kwh_limit=20 snapshots start_kwh and starts @ 32A" {
    $r = Run-Automation "tariff_start" @{
        "sensor.230211289_charger_state"   = "standby"
        "sensor.import_tariff_rate"        = "0.08"
        "sensor.ev_charger_energy"         = "4980.5"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "0"
    }
    Assert-Eq $r.States["input_number.ev_tariff_start_kwh"] "4980.5" "snapshotted start_kwh"
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "started charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 32 "set 32A"
    if (-not $r.States["input_text.ev_charger_last_action"].Contains("limit 20kWh")) {
        throw "Expected limit in log: $($r.States['input_text.ev_charger_last_action'])"
    }
}

Assert-Test "T37: tariff_limit_reached stops charging overnight when solar not ready" {
    $r = Run-Automation "tariff_limit_reached" @{
        "sensor.230211289_charger_state"   = "charging"
        "sensor.import_tariff_rate"        = "0.08"
        "sensor.ev_charger_energy"         = "5000.6"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "4980.5"
        "input_boolean.ev_solar_ready"     = "off"
    }
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $true "stopped at limit"
    Assert-Eq $r.States["input_boolean.ev_tariff_enable"] "on" "ev_tariff_enable kept ON"
    Assert-Eq $r.States["input_number.ev_tariff_kwh_limit"] "20" "limit held until tariff_stop"
}

Assert-Test "T38: tariff_limit_reached hands off to Solar if solar is ready" {
    $r = Run-Automation "tariff_limit_reached" @{
        "sensor.230211289_charger_state"   = "charging"
        "sensor.import_tariff_rate"        = "0.08"
        "sensor.230211289_max_current"     = "32"
        "sensor.230211289_power"           = "7.68"
        "sensor.solar_export_average"      = "5280" # 7680 - 5280 = 2400W -> 10A
        "sensor.ev_charger_energy"         = "5000.5"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "4980.5"
        "input_boolean.ev_solar_enable"    = "on"
        "input_boolean.ev_solar_ready"     = "on"
    }
    Assert-Eq (Has-Action $r "beny_wifi.stop_charging") $false "did not stop"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 10 "throttled to 10A solar"
}

Assert-Test "T39: After limit reached, /5m adjust_current does NOT restart tariff charging" {
    $r = Run-Automation "adjust_current" @{
        "sensor.230211289_charger_state"   = "standby"
        "sensor.import_tariff_rate"        = "0.08"
        "sensor.ev_charger_energy"         = "5000.5"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "4980.5"
        "input_boolean.ev_solar_ready"     = "off"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $false "stayed stopped"
}

Assert-Test "T40: After limit reached, solar_start CAN resume Solar charging even while tariff is still cheap" {
    $r = Run-Automation "solar_start" @{
        "sensor.230211289_charger_state"   = "standby"
        "sensor.import_tariff_rate"        = "0.08"
        "sensor.230211289_max_current"     = "32"
        "sensor.solar_export_average"      = "-2400"
        "sensor.ev_charger_energy"         = "5000.5"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "4980.5"
        "input_boolean.ev_solar_ready"     = "off"
    } $null {
        param($e)
        $e.States["sensor.230211289_charger_state"] = "charging"
        $e.States["sensor.230211289_power"] = "2.4"
        $e.States["sensor.solar_export_average"] = "0"
    }
    Assert-Eq $r.States["input_boolean.ev_solar_ready"] "on" "solar ready ON"
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "started solar charging"
    Assert-Eq (Get-Action $r "beny_wifi.set_max_current")[0].Data["max_current"] 10 "adjusted to 10A solar"
}

Assert-Test "T41: Raising ev_tariff_kwh_limit (20 -> 30) resumes Tariff charging preserving start_kwh" {
    $r = Run-Automation "tariff_limit_changed" @{
        "sensor.230211289_charger_state"   = "standby"
        "sensor.import_tariff_rate"        = "0.08"
        "sensor.ev_charger_energy"         = "5000.5"
        "input_number.ev_tariff_kwh_limit" = "30"
        "input_number.ev_tariff_start_kwh" = "4980.5"
    }
    Assert-Eq (Has-Action $r "beny_wifi.start_charging") $true "resumed tariff charging"
    Assert-Eq $r.States["input_number.ev_tariff_start_kwh"] "4980.5" "baseline preserved"
}

Assert-Test "T42: tariff_stop auto-resets start_kwh and kwh_limit to 0 after tariff window ran" {
    $r = Run-Automation "tariff_stop" @{
        "sensor.230211289_charger_state"   = "standby"
        "sensor.import_tariff_rate"        = "0.30"
        "sensor.ev_charger_energy"         = "5000.5"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "4980.5"
    }
    Assert-Eq $r.States["input_number.ev_tariff_start_kwh"] "0" "start_kwh reset to 0"
    Assert-Eq $r.States["input_number.ev_tariff_kwh_limit"] "0" "kwh_limit auto-reset to 0"
    Assert-Eq $r.States["input_boolean.ev_tariff_enable"] "on" "ev_tariff_enable remains ON"
}

Assert-Test "T43: tariff_stop preserves ev_tariff_kwh_limit if car never charged during that window (start_kwh=0)" {
    $r = Run-Automation "tariff_stop" @{
        "sensor.230211289_charger_state"   = "unplugged"
        "sensor.import_tariff_rate"        = "0.30"
        "input_number.ev_tariff_kwh_limit" = "20"
        "input_number.ev_tariff_start_kwh" = "0"
    }
    Assert-Eq $r.States["input_number.ev_tariff_kwh_limit"] "20" "unused limit preserved for tonight"
}

Write-Host ""
Write-Host "=========================================="
Write-Host "TOTAL: $($passed + $failed) | PASSED: $passed | FAILED: $failed"
Write-Host "=========================================="
if ($failed -gt 0) { exit 1 }
