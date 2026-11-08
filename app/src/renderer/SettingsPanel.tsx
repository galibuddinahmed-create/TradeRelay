import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  MANAGED_BY_CANVAS, NOT_COPIED_BETWEEN_ACCOUNTS, groupsOf, isSettingShown, normaliseValues, riskyChangeNotes, sameValue, settingLabel, validateSetting,
} from '../shared/settings';
import type { Account, Role, SettingValues } from '../shared/types';
import { SettingField } from './SettingField';
import { displayName } from './view';

interface Props {
  account: Account;
  role: Role;
  accounts: Account[];
  // True if the settings were saved. False keeps the edits, e.g. after "Keep editing".
  onApply: (values: SettingValues, notes: ReturnType<typeof riskyChangeNotes>) => Promise<boolean>;
}

const SYNC_TEXT: Record<string, { level: string; text: string }> = {
  applied: { level: 'ok', text: 'The EA is using these settings' },
  applying: { level: 'warn', text: 'Waiting for the EA to take these up' },
  waiting: { level: 'warn', text: 'Saved. The EA will use them when it is attached' },
  error: { level: 'error', text: "The EA can't use these settings" },
  inputs: { level: 'warn', text: 'UseAppSettings is off on this EA, so these are its chart inputs and can only be read here' },
  none: { level: 'idle', text: 'From the EA on the chart. Applying a change here moves them to the app' },
};

export function SettingsPanel({ account, role, accounts, onApply }: Props) {
  const state = account[role];
  const saved = state.values;
  const platform = account.platform;
  const groups = useMemo(() => groupsOf(role, platform), [role, platform]);
  const [draft, setDraft] = useState<SettingValues>({});
  const [search, setSearch] = useState('');
  const [applying, setApplying] = useState(false);
  const [openGroups, setOpenGroups] = useState<Set<string>>(() => new Set([groups[role === 'receiver' ? 1 : 0].title]));

  // A different account or role starts afresh
  useEffect(() => {
    setDraft({});
    setSearch('');
    setOpenGroups(new Set([groups[role === 'receiver' ? 1 : 0].title]));
  }, [account.key, role]);

  const values = useMemo(() => ({ ...saved, ...draft }), [saved, draft]);
  const settings = useMemo(() => groups.flatMap((group) => group.settings), [groups]);

  const onChange = useCallback((name: string, value: string) => {
    setDraft((current) => ({ ...current, [name]: value }));
  }, []);

  const changed = useMemo(() => settings.filter((setting) => {
    const value = draft[setting.name];
    return value !== undefined && !sameValue(setting, value, saved[setting.name] ?? setting.default);
  }), [settings, draft, saved]);

  const errors = useMemo(() => {
    const found: Record<string, string> = {};
    for (const setting of settings) {
      if (draft[setting.name] === undefined) continue;
      const error = validateSetting(setting, draft[setting.name]);
      if (error) found[setting.name] = error;
    }
    return found;
  }, [settings, draft]);

  const query = search.trim().toLowerCase();
  const readOnly = state.sync === 'inputs';
  const others = accounts.filter((other) => other.key !== account.key && (other[role].fromApp || other[role].online));
  const sync = platform === 'ctrader'
    ? { ...SYNC_TEXT[state.sync], text: SYNC_TEXT[state.sync].text.replace(/\bEA\b/g, 'cBot').replace('on the chart', 'in cTrader').replace('chart inputs', 'parameters in cTrader') }
    : SYNC_TEXT[state.sync];
  const hasErrors = Object.keys(errors).length > 0;

  const copyFrom = (key: string) => {
    const source = accounts.find((other) => other.key === key);
    if (!source) return;
    const copied: SettingValues = {};
    for (const setting of settings) {
      if (!NOT_COPIED_BETWEEN_ACCOUNTS.has(setting.name)) copied[setting.name] = source[role].values[setting.name] ?? setting.default;
    }
    setDraft(normaliseValues(role, copied, platform));
  };

  const toggleGroup = (title: string) => {
    setOpenGroups((current) => {
      const next = new Set(current);
      if (next.has(title)) next.delete(title);
      else next.add(title);
      return next;
    });
  };

  const apply = async () => {
    const edits = Object.fromEntries(changed.map((setting) => [setting.name, draft[setting.name]]));
    setApplying(true);
    const saved = await onApply(edits, riskyChangeNotes(role, changed.map((setting) => setting.name)));
    setApplying(false);
    if (saved) setDraft({});
  };

  return (
    <div className="settings">
      <div className="settings-tools">
        <input className="search" type="search" placeholder={`Search ${settings.length} settings`} value={search} onChange={(event) => setSearch(event.target.value)} spellCheck={false} />
        {others.length > 0 && !readOnly && (
          <select className="copy-from" value="" onChange={(event) => copyFrom(event.target.value)} aria-label="Copy settings from another account">
            <option value="">Copy from…</option>
            {others.map((other) => <option key={other.key} value={other.key}>{displayName(other)} #{other.login}</option>)}
          </select>
        )}
      </div>
      <div className={`sync-line sync-${sync.level}`}><i />{sync.text}</div>

      <div className="settings-groups">
        {groups.map((group) => {
          const visible = group.settings.filter((setting) => {
            if (MANAGED_BY_CANVAS.has(setting.name)) return false;
            if (query) {
              return setting.name.toLowerCase().includes(query) || settingLabel(setting).toLowerCase().includes(query);
            }
            return isSettingShown(role, setting.name, values);
          });
          if (!visible.length) return null;

          const open = !!query || openGroups.has(group.title);
          const editedCount = visible.filter((setting) => changed.includes(setting)).length;
          const title = group.title.replace(/\s*\(.*\)$/, '');
          // cTrader has no server time, so its receiver goes by the time cTrader shows
          let note = group.title.match(/\((.*)\)$/)?.[1];
          if (note && platform === 'ctrader') note = note.replace('broker time', 'the time shown in cTrader');

          return (
            <section key={group.title} className={`group ${open ? 'is-open' : ''}`}>
              <button type="button" className="group-head" aria-expanded={open} onClick={() => toggleGroup(group.title)}>
                <span>{title}</span>
                {editedCount > 0 && <span className="group-count">{editedCount} edited</span>}
                <svg className="chevron" viewBox="0 0 12 12" aria-hidden="true"><path d="M3 4.5 6 7.5 9 4.5" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" /></svg>
              </button>
              {open && (
                <div className="group-body">
                  {note && <p className="group-note">{note}</p>}
                  <fieldset disabled={readOnly}>
                    {visible.map((setting) => (
                      <SettingField
                        key={setting.name}
                        setting={setting}
                        value={values[setting.name] ?? setting.default}
                        saved={saved[setting.name] ?? setting.default}
                        error={errors[setting.name]}
                        onChange={onChange}
                      />
                    ))}
                  </fieldset>
                </div>
              )}
            </section>
          );
        })}
        {query && settings.every((setting) => MANAGED_BY_CANVAS.has(setting.name) || !(setting.name.toLowerCase().includes(query) || settingLabel(setting).toLowerCase().includes(query))) && (
          <p className="empty-note">No settings match “{search.trim()}”.</p>
        )}
      </div>

      {changed.length > 0 && (
        <div className="apply-bar">
          <span>{changed.length === 1 ? '1 change' : `${changed.length} changes`}</span>
          <button type="button" className="button" onClick={() => setDraft({})}>Discard</button>
          <button type="button" className="button button-primary" disabled={hasErrors || applying} onClick={() => void apply()}>Apply</button>
        </div>
      )}
    </div>
  );
}
