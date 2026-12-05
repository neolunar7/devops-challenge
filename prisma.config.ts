import "dotenv/config";
import path from "node:path";
import { defineConfig } from "prisma/config";
import { databaseUrl } from "./lib/db-url";

export default defineConfig({
  schema: path.join("prisma", "schema.prisma"),
  datasource: {
    url: databaseUrl(),
  },
  migrations: {
    path: path.join("prisma", "migrations"),
  }
});

