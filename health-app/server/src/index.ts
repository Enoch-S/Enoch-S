import fs from "node:fs";
import { createAiClient } from "./ai/client.js";
import { createApp } from "./app.js";
import { loadConfig } from "./config.js";
import { createDb, migrate } from "./db.js";
import { ImageStore } from "./images.js";

if (fs.existsSync(".env")) process.loadEnvFile(".env");

const config = loadConfig();
const db = createDb(config.databaseUrl);
await migrate(db);

const images = new ImageStore(config.uploadDir);
await images.init();

const app = createApp({ config, db, images, ai: createAiClient(config) });
const server = app.listen(config.port, () => {
  console.log(`Listening on port ${config.port}${config.aiMock ? " (AI_MOCK: scripted replies, no Claude calls)" : ""}`);
});

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => {
    server.close(() => {
      void db.end().then(() => process.exit(0));
    });
  });
}
