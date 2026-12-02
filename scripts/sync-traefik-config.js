const fs = require("node:fs");
const path = require("node:path");

function loadDotEnv(envPath) {
  if (!fs.existsSync(envPath)) return;
  const lines = fs.readFileSync(envPath, "utf8").split(/\r?\n/);
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eqIdx = line.indexOf("=");
    if (eqIdx <= 0) continue;
    const key = line.slice(0, eqIdx).trim();
    let val = line.slice(eqIdx + 1).trim();
    if (
      (val.startsWith('"') && val.endsWith('"')) ||
      (val.startsWith("'") && val.endsWith("'"))
    ) {
      val = val.slice(1, -1);
    }
    if (process.env[key] === undefined || process.env[key] === "") {
      process.env[key] = val;
    }
  }
}

loadDotEnv(path.resolve(process.cwd(), ".env"));

const secret = process.env.GATEWAY_INTERNAL_SECRET;
if (!secret || secret.length < 32) {
  console.error(
    "[Traefik Config Sync] FATAL: GATEWAY_INTERNAL_SECRET is not set or too short (minimum 32 characters).",
  );
  console.error(
    "[Traefik Config Sync] Set the variable in your .env file or CI/CD environment before running this script.",
  );
  process.exit(1);
}

const templatePath = path.resolve(process.cwd(), "traefik/dynamic.yml");
const generatedDir = path.resolve(process.cwd(), "traefik/generated");
const outputPath = path.resolve(generatedDir, "dynamic.yml");

if (!fs.existsSync(templatePath)) {
  console.error(`[Traefik Config Sync] ${templatePath} not found`);
  process.exit(1);
}

let content = fs.readFileSync(templatePath, "utf8");

if (content.includes("__GATEWAY_INTERNAL_SECRET__")) {
  content = content.replaceAll("__GATEWAY_INTERNAL_SECRET__", secret);
} else if (/X-Gateway-Secret:\s*".*"/g.test(content)) {
  content = content.replace(
    /X-Gateway-Secret:\s*".*"/g,
    `X-Gateway-Secret: "${secret}"`,
  );
} else if (
  /inject-gateway-secret:\s*\r?\n\s*headers:\s*\r?\n\s*customRequestHeaders:/g.test(
    content,
  )
) {
  content = content.replace(
    /(inject-gateway-secret:\s*\r?\n\s*headers:\s*\r?\n\s*customRequestHeaders:)/g,
    `$1\n          X-Gateway-Secret: "${secret}"`,
  );
}

content = content.replace(
  /customRequestHeaders:\s*\r?\n\s*X-Request-Id:\s*""/g,
  `customResponseHeaders:\n          X-Gateway: "Traefik-v3"`,
);

fs.mkdirSync(generatedDir, { recursive: true });
fs.writeFileSync(outputPath, content, "utf8");
console.log(
  `[Traefik Config Sync] Successfully rendered traefik/generated/dynamic.yml (secret length: ${secret.length})`,
);
