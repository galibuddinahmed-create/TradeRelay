import { memo } from 'react';
import { sameValue, settingLabel } from '../shared/settings';
import type { Setting } from '../shared/types';

interface Props {
  setting: Setting;
  value: string;
  saved: string;
  error?: string;
  onChange: (name: string, value: string) => void;
}

function rgbToHex(value: string): string {
  const parts = value.split(',').map((part) => Math.max(0, Math.min(255, Number(part) || 0)));
  return `#${parts.map((part) => part.toString(16).padStart(2, '0')).join('')}`;
}

function hexToRgb(hex: string): string {
  return [1, 3, 5].map((start) => parseInt(hex.slice(start, start + 2), 16)).join(',');
}

function dateFromUnix(value: string): string {
  const seconds = Number(value);
  return seconds > 0 ? new Date(seconds * 1000).toISOString().slice(0, 10) : '';
}

function unixFromDate(value: string): string {
  return value ? String(Math.floor(Date.parse(`${value}T00:00:00Z`) / 1000)) : '0';
}

function Control({ setting, value, onChange }: Pick<Props, 'setting' | 'value' | 'onChange'>) {
  const id = `field-${setting.name}`;
  switch (setting.type) {
    case 'bool':
      return (
        <button
          id={id}
          type="button"
          role="switch"
          aria-checked={value === 'true'}
          aria-label={settingLabel(setting)}
          className={`switch ${value === 'true' ? 'on' : ''}`}
          onClick={() => onChange(setting.name, value === 'true' ? 'false' : 'true')}
        >
          <i />
        </button>
      );
    case 'enum':
      return (
        <select id={id} value={value} onChange={(event) => onChange(setting.name, event.target.value)}>
          {setting.options?.map((option) => <option key={option.value} value={option.value}>{option.label}</option>)}
        </select>
      );
    case 'color':
      return <input id={id} type="color" value={rgbToHex(value)} onChange={(event) => onChange(setting.name, hexToRgb(event.target.value))} />;
    case 'datetime':
      return <input id={id} type="date" value={dateFromUnix(value)} onChange={(event) => onChange(setting.name, unixFromDate(event.target.value))} />;
    case 'int':
    case 'long':
    case 'double':
      return <input id={id} className="input-number" type="text" inputMode="decimal" spellCheck={false} value={value} onChange={(event) => onChange(setting.name, event.target.value)} />;
    default:
      return <input id={id} type="text" spellCheck={false} value={value} onChange={(event) => onChange(setting.name, event.target.value)} />;
  }
}

function SettingFieldInner({ setting, value, saved, error, onChange }: Props) {
  const wide = setting.type === 'string' || setting.type === 'enum';
  const edited = !sameValue(setting, value, saved);
  const notDefault = !sameValue(setting, value, setting.default);

  return (
    <div className={`field ${wide ? 'field-wide' : ''} ${edited ? 'is-edited' : ''} ${error ? 'has-error' : ''}`} data-setting={setting.name}>
      <div className="field-text">
        <label htmlFor={`field-${setting.name}`}>{settingLabel(setting)}</label>
        <span className="field-name">
          {setting.name}
          {notDefault && (
            <button type="button" className="field-reset" onClick={() => onChange(setting.name, setting.default)} title={`Back to the default: ${setting.default || '(blank)'}`}>
              Reset
            </button>
          )}
        </span>
      </div>
      <div className="field-control">
        <Control setting={setting} value={value} onChange={onChange} />
      </div>
      {error && <div className="field-error">{error}</div>}
    </div>
  );
}

export const SettingField = memo(SettingFieldInner);
