#!/usr/bin/env node
// Installed under a private name as the selected cjc. Forward even version queries.
import { appendFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';

const args = process.argv.slice(2);
appendFileSync(process.env.LC_COMPILATIONS, JSON.stringify({
  args, cwd: process.cwd(), value: process.env.LC_TEST_COMPILE,
}) + '\n');
const result = spawnSync(process.env.LC_COMPILER, args, { stdio: 'inherit' });
if (result.error) throw result.error;
process.exitCode = result.status ?? 1;
