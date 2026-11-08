// Drives the real app against simulated terminals, with real mouse input, and checks what
// reaches the files the EAs read. Nothing outside a temporary folder is touched.
//
//   npm run e2e                  (TRADERELAY_E2E_SHOTS=<folder> keeps screenshots)
//
// TRADERELAY_E2E_EXE=<path to TradeRelay.exe> tests the packaged app instead.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { _electron as electron } from 'playwright-core';

const appRoot = join(dirname(fileURLToPath(import.meta.url)), '..');
const electronPath = createRequire(import.meta.url)('electron');
const shots = process.env.TRADERELAY_E2E_SHOTS ?? null;
if (shots) mkdirSync(shots, { recursive: true });

const FUSION = '510201_FusionMarkets-Demo';
const FTMO = '531004412_FTMO-Server4';
const LITE = '41002233_LiteFinance-MT5-Demo';
const ULTIMA = '880123_UltimaMarkets-Demo';
const CITY = '7100456_CityTradersImperium-Real';
const CTRADER = '5203311_cTrader-IC_Markets';

// The real terminals' shared folder, to prove afterwards that the test left it alone. Only the
// app writes .cfg files there; EAs running in real terminals rewrite their other files every second.
function realFolderSignature() {
  const folder = join(process.env.APPDATA, 'MetaQuotes', 'Terminal', 'Common', 'Files', 'TradeRelay', 'app');
  if (!existsSync(folder)) return 'absent';
  return readdirSync(folder).filter((name) => name.endsWith('.cfg')).sort().map((name) => {
    const stat = statSync(join(folder, name));
    return `${name}:${stat.size}:${stat.mtimeMs}`;
  }).join('|');
}

const realBefore = realFolderSignature();
const sandbox = mkdtempSync(join(tmpdir(), 'traderelay-e2e-'));
const appFolder = join(sandbox, 'Common', 'Files', 'TradeRelay', 'app');

const simulator = spawn(process.execPath, [join(appRoot, 'tools', 'simulate-terminals.mjs'), sandbox, '--attach-after=2', '--static'], { stdio: 'pipe' });
let simulatorLog = '';
simulator.stdout.on('data', (data) => { simulatorLog += data; });
simulator.stderr.on('data', (data) => { simulatorLog += data; });

const readCfg = (key, role) => {
  const path = join(appFolder, `${key}.${role}.cfg`);
  if (!existsSync(path)) return null;
  return Object.fromEntries(readFileSync(path, 'utf8').split('\n').filter((line) => line.includes('=')).map((line) => [line.slice(0, line.indexOf('=')), line.slice(line.indexOf('=') + 1)]));
};

const packagedExe = process.env.TRADERELAY_E2E_EXE;
const app = await electron.launch({
  executablePath: packagedExe ?? electronPath,
  args: packagedExe ? [] : [appRoot],
  cwd: appRoot,
  env: { ...process.env, TRADERELAY_SANDBOX: sandbox },
});

const results = [];
async function step(name, run) {
  await run();
  results.push(name);
  console.log(`  ok  ${name}`);
}

let failed = null;
try {
  const page = await app.firstWindow();
  const consoleErrors = [];
  page.on('console', (message) => { if (message.type() === 'error') consoleErrors.push(message.text()); });
  page.on('pageerror', (error) => consoleErrors.push(String(error)));
  await page.setViewportSize({ width: 1360, height: 860 }).catch(() => undefined);

  const shot = async (name) => {
    if (shots) await page.screenshot({ path: join(shots, `${name}.png`) });
  };

  const node = (key) => page.locator(`.react-flow__node[data-id="${key}"]`);
  const waitForText = (locator, text, timeout = 15000) => locator.filter({ hasText: text }).first().waitFor({ timeout });

  // Drags from one account's right dot to another's left dot, with the real mouse
  const dragConnection = async (fromKey, toKey) => {
    const from = await node(fromKey).locator('.port-out').boundingBox();
    const to = await node(toKey).locator('.port-in').boundingBox();
    await page.mouse.move(from.x + from.width / 2, from.y + from.height / 2);
    await page.mouse.down();
    await page.mouse.move((from.x + to.x) / 2, (from.y + to.y) / 2, { steps: 6 });
    await page.mouse.move(to.x + to.width / 2, to.y + to.height / 2, { steps: 6 });
    await page.mouse.up();
  };

  await step('shows every terminal as an account, without any setup', async () => {
    await page.locator('.react-flow__node').first().waitFor();
    for (const key of [FUSION, FTMO, LITE, ULTIMA, CITY]) await node(key).waitFor();
    await shot('01-first-open');
  });

  await step('the top bar installs the EAs into every terminal, after asking', async () => {
    const eaFile = join(sandbox, 'A1F00D0000000000000000000000000A', 'MQL5', 'Experts', 'TradeRelay', 'TradeRelay Sender.ex5');
    assert.equal(existsSync(eaFile), false);
    await page.locator('.topbar-actions button', { hasText: 'EAs in 5 terminals' }).click();
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'restarts with the new version');
    await shot('01b-install-dialog');
    await dialog.locator('button', { hasText: 'Install' }).click();
    await page.locator('.topbar-actions button', { hasText: 'EAs in 5 terminals' }).waitFor({ state: 'detached' });
    assert.ok(statSync(eaFile).size > 1000, 'the real compiled EA was copied');
  });

  await step('shows a manual setup from chart inputs as a live connection', async () => {
    await waitForText(node(FUSION), 'Live');
    await waitForText(node(FTMO), 'Copying');
    await page.waitForFunction(() => document.querySelectorAll('.react-flow__edge').length === 1);
    assert.equal(readCfg(FTMO, 'receiver'), null, 'the app must not take over an EA on its own');
    await page.waitForTimeout(1200);
    await shot('02-existing-connection');
  });

  await step('dragging between accounts asks first, and shows the facts', async () => {
    await dragConnection(FUSION, LITE);
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'Copy trades between these accounts?');
    await waitForText(dialog, 'Only copy trades opened from now on');
    await shot('03-connect-dialog');
    assert.equal(readCfg(LITE, 'receiver'), null, 'nothing is written until confirmed');
  });

  await step('cancelling leaves everything as it was', async () => {
    await page.locator('dialog[open] button', { hasText: 'Cancel' }).click();
    assert.equal(readCfg(LITE, 'receiver'), null);
    assert.equal(await page.locator('.react-flow__edge').count(), 1);
  });

  await step('confirming connects them on the sender’s existing channel', async () => {
    await dragConnection(FUSION, LITE);
    await page.locator('dialog[open] button', { hasText: 'Connect' }).click();
    await page.locator('dialog[open]').waitFor({ state: 'detached' }).catch(() => undefined);
    await page.waitForFunction(() => document.querySelectorAll('.react-flow__edge').length === 2);

    const receiver = readCfg(LITE, 'receiver');
    assert.equal(receiver.Channel, 'main');
    assert.ok(Number(receiver['@LinkedAt']) > 0, 'copies only new trades by default');
    assert.equal(readCfg(FUSION, 'sender').Channel, 'main', 'the sender keeps its channel');
  });

  await step('the setup steps show until the EA is attached, then it goes live', async () => {
    const inspector = page.locator('.inspector');
    await inspector.waitFor();
    await shot('04-setup-steps');
    await waitForText(node(LITE), 'Copying', 20000);
    await waitForText(inspector, 'Copies from');
    await shot('05-receiver-live');
  });

  await step('only new trades were copied, as chosen', async () => {
    const status = readFileSync(join(appFolder, `${LITE}.receiver.status`), 'utf8');
    assert.match(status, /copies=0/);
    assert.match(status, /senderItems=2/);
    assert.match(status, /it was open before this receiver was connected/);
  });

  await step('fans out: one sender can feed another receiver', async () => {
    await page.keyboard.press('Escape');
    await dragConnection(FUSION, ULTIMA);
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await dialog.locator('label', { hasText: 'Also copy' }).click();
    await shot('06-copy-open-trades');
    await dialog.locator('button', { hasText: 'Connect' }).click();
    await page.waitForFunction(() => document.querySelectorAll('.react-flow__edge').length === 3);
    assert.equal(readCfg(ULTIMA, 'receiver')['@LinkedAt'], undefined);
    await waitForText(node(ULTIMA), 'Copying', 20000);
    await page.waitForFunction((key) => document.querySelector(`.react-flow__node[data-id="${key}"]`)?.textContent.includes('Copies2'), ULTIMA, { timeout: 8000 });
  });

  await step('a loop is refused while dragging, with nothing written', async () => {
    await dragConnection(LITE, FUSION);
    await page.waitForTimeout(300);
    assert.equal(await page.locator('dialog[open]').count(), 0);
    assert.equal(readCfg(FUSION, 'receiver'), null);
    assert.equal(readCfg(LITE, 'sender'), null);
  });

  await step('the settings panel edits a value and the EA takes it up', async () => {
    await node(ULTIMA).click();
    const inspector = page.locator('.inspector');
    await inspector.locator('.tabs button', { hasText: 'Receiver settings' }).click();
    await shot('07-settings');

    // The lot size group shows only the value for the chosen method
    await page.waitForSelector('[data-setting="LotSizeMultiplier"]');
    assert.equal(await page.locator('[data-setting="CashRiskPercent"]').count(), 0);
    await page.locator('[data-setting="LotSizing"] select').selectOption({ label: '% risk: percent of equity at the s/l' });
    await page.waitForSelector('[data-setting="CashRiskPercent"]');
    assert.equal(await page.locator('[data-setting="LotSizeMultiplier"]').count(), 0);

    const risk = page.locator('[data-setting="CashRiskPercent"] input');
    await risk.fill('nonsense');
    await waitForText(page.locator('[data-setting="CashRiskPercent"]'), 'Enter a number');
    assert.equal(await page.locator('.apply-bar .button-primary').isDisabled(), true, "a bad value can't be applied");
    await shot('08-settings-error');

    await risk.fill('0.75');
    await waitForText(page.locator('.apply-bar'), '2 changes');
    await page.locator('.apply-bar .button-primary').click();
    await page.locator('.apply-bar').waitFor({ state: 'detached' });

    const saved = readCfg(ULTIMA, 'receiver');
    assert.equal(saved.LotSizing, '6');
    assert.equal(saved.CashRiskPercent, '0.75');
    assert.equal(saved.Channel, 'main');
    await waitForText(page.locator('.sync-line'), 'The EA is using these settings');
    await waitForText(page.locator('.react-flow__edge-labels, .react-flow__edgelabel-renderer').first(), '0.75% of equity');
    await shot('09-settings-applied');
  });

  await step('a change that affects open trades asks first', async () => {
    await page.locator('.search').fill('invert');
    await page.locator('[data-setting="InvertTrades"] .switch').click();
    await page.locator('.apply-bar .button-primary').click();
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'they will be closed');
    await shot('10-risky-change');
    await dialog.locator('button', { hasText: 'Keep editing' }).click();
    assert.equal(readCfg(ULTIMA, 'receiver').InvertTrades, 'false');

    // "Keep editing" keeps the edit, ready to apply or discard
    await page.locator('.apply-bar').waitFor();
    assert.equal(await page.locator('[data-setting="InvertTrades"] .switch').getAttribute('aria-checked'), 'true');
    await page.locator('.apply-bar button', { hasText: 'Discard' }).click();
    await page.locator('.apply-bar').waitFor({ state: 'detached' });
    assert.equal(await page.locator('[data-setting="InvertTrades"] .switch').getAttribute('aria-checked'), 'false');
    await page.locator('.search').fill('');
  });

  await step('searching finds settings across every group', async () => {
    await page.locator('.search').fill('drawdown');
    await page.waitForSelector('[data-setting="StopTradingAtDrawdownPercent"]');
    await page.locator('.search').fill('zzzz');
    await waitForText(page.locator('.settings-groups'), 'No settings match');
    await page.locator('.search').fill('');
  });

  await step('pause all pauses every receiver in use, and only those', async () => {
    await page.locator('.topbar-actions button', { hasText: 'Pause all' }).click();
    await page.locator('.topbar-actions button', { hasText: 'Resume all' }).waitFor();
    assert.equal(readCfg(LITE, 'receiver').IgnoreNewEntrySignals, 'true');
    assert.equal(readCfg(ULTIMA, 'receiver').IgnoreNewEntrySignals, 'true');
    assert.equal(readCfg(CITY, 'receiver'), null);
    await waitForText(node(LITE), 'Paused', 8000);
    await page.waitForTimeout(800);
    await shot('11-paused');
    await page.locator('.topbar-actions button', { hasText: 'Resume all' }).click();
    await page.locator('.topbar-actions button', { hasText: 'Pause all' }).waitFor();
    assert.equal(readCfg(LITE, 'receiver').IgnoreNewEntrySignals, 'false');
  });

  await step('disconnecting warns about open copies and leaves them open', async () => {
    await page.locator('.inspector .icon-button').click();
    const edge = page.locator(`.react-flow__edge[data-id="${FUSION}->${ULTIMA}"], [data-testid="rf__edge-${FUSION}->${ULTIMA}"]`).first();
    await edge.locator('path').last().click({ force: true });
    await page.locator('.link-disconnect').click();
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'stay open at their own s/l and t/p');
    await shot('12-disconnect');
    await dialog.locator('button', { hasText: 'Disconnect' }).click();
    await page.waitForFunction(() => document.querySelectorAll('.react-flow__edge').length === 2);
    assert.equal(readCfg(ULTIMA, 'receiver').Channel, '');
    await waitForText(node(ULTIMA), 'Idle', 8000);
  });

  await step('a problem the EA reports shows on the account', async () => {
    await dragConnection(FUSION, CITY);
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'is a live account');
    await shot('13-live-account-warning');
    await dialog.locator('button', { hasText: 'Connect' }).click();
    await waitForText(node(CITY), 'Paused', 20000);
    await waitForText(page.locator('.inspector'), 'Algo Trading is turned off');
    await page.waitForTimeout(1200);
    await shot('14-overview');
  });

  await step('a layout and a name are remembered', async () => {
    await page.locator('.nickname').fill('Prop account');
    await page.locator('.nickname').blur();
    await waitForText(node(CITY), 'Prop account', 5000);
    const layout = JSON.parse(readFileSync(join(sandbox, 'app-data', 'layout.json'), 'utf8'));
    assert.equal(layout.nicknames[CITY], 'Prop account');
  });

  await step('a cTrader account shows once its cBot runs, and can only receive', async () => {
    await page.locator('.inspector .icon-button').click();
    await waitForText(node(CTRADER), 'cTrader');
    await waitForText(node(CTRADER), 'Waiting');
    assert.equal(await node(CTRADER).locator('.port-out').count(), 0);
    assert.equal(await node(CTRADER).locator('.port-in').count(), 1);
  });

  await step('connecting an MT5 sender to it gives it the receiver settings and its own', async () => {
    await dragConnection(FUSION, CTRADER);
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'Copy trades between these accounts?');
    await dialog.locator('button', { hasText: 'Connect' }).click();
    await waitForText(node(CTRADER), 'Copying', 20000);
    const cfg = readCfg(CTRADER, 'receiver');
    assert.equal(cfg.Channel, readCfg(FUSION, 'sender').Channel);
    assert.equal(cfg.AlertEmailAddress, '');
    assert.equal(readCfg(LITE, 'receiver').AlertEmailAddress, undefined, 'an MT5 receiver must not get a setting it doesn’t know');

    await page.locator('.tabs button', { hasText: 'Receiver settings' }).click();
    await waitForText(page.locator('.settings-groups'), '15. cTrader');
    await page.locator('.group-head', { hasText: 'Trading hours' }).click();
    await waitForText(page.locator('.settings-groups'), 'the time shown in cTrader');
    await shot('15-ctrader-settings');
  });

  await step('the top bar explains how to add a cTrader account', async () => {
    assert.ok(packagedExe || existsSync(join(appRoot, '..', 'EAs', 'TradeRelay Receiver.algo')), 'Build the cBot first: scripts\\build.ps1');
    await page.locator('.topbar-actions button', { hasText: 'Add cTrader account' }).click();
    const dialog = page.locator('dialog[open]');
    await dialog.waitFor();
    await waitForText(dialog, 'allow it full access');
    await shot('16-add-ctrader');
    await dialog.locator('button', { hasText: 'Install the cBot' }).click();
    await waitForText(page.locator('.toast'), 'simulated');
  });

  await step('the window had no script errors', async () => {
    assert.deepEqual(consoleErrors, []);
  });

  await step('the real terminals’ folder was left alone', async () => {
    assert.equal(realFolderSignature(), realBefore);
  });
} catch (error) {
  failed = error;
  const page = app.windows()[0];
  if (shots && page) await page.screenshot({ path: join(shots, 'failure.png') }).catch(() => undefined);
} finally {
  await app.close().catch(() => undefined);
  simulator.kill();
  await new Promise((resolve) => setTimeout(resolve, 300));
  rmSync(sandbox, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}

if (failed) {
  console.error(`\nFAILED after ${results.length} steps:\n`, failed);
  console.error('\nSimulator log:\n', simulatorLog);
  process.exit(1);
}
console.log(`\nAll ${results.length} steps passed`);
