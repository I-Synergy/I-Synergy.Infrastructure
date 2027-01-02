"""Checks the patterns of modules/front-door-firewall.bicep: which addresses they stop, and which must pass.

Reads the compiled module, so it tests what Azure gets:

    az bicep build --file modules/front-door-firewall.bicep --stdout | python3 scripts/test-firewall-rules.py
"""

import json
import re
import sys

LONGEST = 256  # Characters that Front Door accepts in one pattern
MOST = 5  # Regular expressions that Front Door accepts in one policy
TEXTS = 10  # Texts that Front Door accepts in one condition

STOPPED = {
    "BlockDotFiles": ["/.env", "/a/b/.env", "//.env", "/.git/config", "/.aws/credentials", "/x/.well-known/a", "/%2Eenv"],
    "BlockScripts": ["/index.php", "/a/phpinfo.php", "/wp-config.php.bak", "/trace.axd", "/x.ASPX?a=1", "/index.php/a", "/i.php~",
                     "/.well-known/acme-challenge/index.php", "/wp-admin/", "/blog/wp-json/", "/wp-sitemap.xml", "/wp-includes/a.js"],
    "BlockServerTools": ["/actuator/env", "/api/actuator/health", "/telescope/requests", "/_ignition/health-check", "/server-status",
                         "/v2/_catalog", "/@vite/env", "/login.action", "/debug/default/view", "/___proxy_subdomain_x", "/ecp/a.js"],
    "BlockConsoles": ["/console/", "/graphql", "/api/graphql", "/api/gql"],
    "BlockBackups": ["/web.config", "/web.config~", "/web.config.bak", "/docker-compose.yml", "/backup.sql.gz", "/a/terraform.tfstate.backup"],
    "BlockConfigurationScripts": ["/config.json", "/env.js", "/appsettings.json", "/appsettings.Production.json", "/firebase-config.json",
                                  "/service-account.json", "/gcp-credentials.json", "/assets/env-config.js?v=1"],
    "BlockSourceFiles": ["/package.json", "/app/package-lock.json", "/bun.lock", "/Pipfile.lock", "/requirements.txt", "/go.sum",
                         "/node_modules/a.js", "/variables.tf", "/www.git/config", "/config/environments/staging.rb"],
    "BlockSecretFiles": ["/kubeconfig", "/.kube/kubeconfig", "/privkey.pem", "/sftp-config.json", "/serviceAccountKey.json",
                         "/firebase-adminsdk.json", "/terraform.tfvars"],
}
PASSED = [
    "/", "/.well-known", "/.well-known/openid-configuration", "/.well-known/jwks?x=1", "/robots.txt", "/sitemap.xml", "/sitemap.xml.gz",
    "/manifest.json", "/openapi/v1.json", "/_framework/blazor.web.js", "/_blazor?id=1", "/js/tailwind.config.js", "/js/asp.net.js",
    "/img/a.b.png", "/api/v1/settings", "/download?file=x.zip", "/account/login?returnUrl=/.env",
    "/connect/authorize?redirect_uri=https%3A%2F%2Fexample.com%2F.env%2Fa.php",
    "/connect/authorize?redirect_uri=https://example.com/wp-admin/config.json",
]
# Microsoft does not say whether the address holds the scheme and host, so both must work.
HOSTS = ["", "https://www.example.com:443", "https://shop.php:443"]


def value(text: str, variables: dict[str, str]) -> str:
    """The text of a variable that Bicep compiled to [format('...', variables('a'), ...)], or plain text."""
    if not (call := re.fullmatch(r"\[format\('(.*)'((?:, variables\('\w+'\))+)\)\]", text)):
        return text
    parts = [variables[name] for name in re.findall(r"variables\('(\w+)'\)", call[2])]
    return re.sub(r"\{(\d+)\}", lambda match: parts[int(match[1])], call[1])


def main() -> None:
    variables = json.load(sys.stdin)["variables"]
    source = variables["scannerRules"] + variables["configurationRules"]
    rules = {rule["name"]: (value(rule.get("pattern", ""), variables), value(rule.get("except", ""), variables)) for rule in source}
    texts = {rule["name"]: rule["texts"] for rule in source if "texts" in rule}
    problems = [f"{name}: longer than {LONGEST}" for name, patterns in rules.items() if max(map(len, patterns)) > LONGEST]
    if (count := sum(1 for patterns in rules.values() for pattern in patterns if pattern)) > MOST:
        problems.append(f"{count} regular expressions, more than {MOST}")
    problems += [f"{name}: more than {TEXTS} texts, or a text with capitals" for name, found in texts.items()
                 if len(found) > TEXTS or any(text != text.lower() for text in found)]
    if rules.keys() != STOPPED.keys():
        problems.append(f"rules without examples, or the other way round: {rules.keys() ^ STOPPED.keys()}")

    def stops(name: str, address: str) -> bool:
        address = re.sub(r"%([0-9A-Fa-f]{2})", lambda match: chr(int(match[1], 16)), address).lower()
        if name in texts:
            return any(text in address for text in texts[name])
        pattern, exception = rules[name]
        return bool(re.search(pattern, address)) and not (exception and re.search(exception, address))

    for host in HOSTS:
        problems += [f"{name} does not stop {host}{path}" for name in rules.keys() & STOPPED.keys() for path in STOPPED[name]
                     if not stops(name, host + path)]
        problems += [f"{name} stops {host}{path}" for name in rules for path in PASSED if stops(name, host + path)]
    if problems:
        sys.exit("\n".join(problems))
    print(f"{len(rules)} firewall rules OK")


if __name__ == "__main__":
    main()
