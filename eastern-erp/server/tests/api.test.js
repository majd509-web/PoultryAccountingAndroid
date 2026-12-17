import test from "node:test";
import assert from "node:assert/strict";

test("production API requires a strong JWT secret", async()=>{
  const old=process.env.JWT_SECRET;
  delete process.env.JWT_SECRET;
  await assert.rejects(import("../src/server.js?missing-secret-test"),/JWT_SECRET must be at least 32 characters/);
  if(old) process.env.JWT_SECRET=old;
});
