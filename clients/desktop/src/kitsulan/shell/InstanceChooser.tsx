// SPDX-License-Identifier: AGPL-3.0-or-later
// Экран «Адрес сервера» оболочки (Р320, Р330). В приложении Tauri клиент внутри приложения, у адреса
// страницы своего инстанса нет: при первом запуске человек вводит адрес сервера. Тот же экран — по
// «Сменить сервер» на экране входа окна. Адрес проверяется описанием инстанса (`GetInstanceInfo`):
// человек видит имя сервера и подтверждает, что входит именно туда.

import {ReleaseLan} from '@app/kitsulan/shell/ReleaseLan';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import styles from '@app/kitsulan/shell/InstanceChooser.module.css';
import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import {type DiscoverySource, InvalidInstance, parseAddress, resolveInstance, ServiceDisabled, type SrvTarget} from '@app/kitsulan/instance/ResolveInstance';
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {invoke} from '@tauri-apps/api/core';
import {shellText} from '@app/kitsulan/shell/ShellText';
import {Code, ConnectError} from '@connectrpc/connect';
import {type FormEvent, useEffect, useRef, useState} from 'react';

type Step =
	| {readonly kind: 'input'; readonly error: string | null}
	| {readonly kind: 'checking'}
	| {readonly kind: 'found'; readonly address: string; readonly name: string; readonly setupRequired: boolean;
			readonly source: DiscoverySource; readonly key: string; readonly changed: boolean; readonly pin: string};

async function probe(address: string, signal: AbortSignal) {
	const api = createKitsulanApi(address, () => null, (url, init) => fetch(url, {
		...init, credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer',
	}));
	const info = await api.instance.getInstanceInfo({}, {signal});
	if (info.instance?.publicKey.length !== 32) throw new InvalidInstance();
	return {name: info.instance.name.trim() || new URL(address).host, setupRequired: info.setupRequired,
		key: Array.from(info.instance.publicKey, (v) => v.toString(16).padStart(2, '0')).join('')};
}

function previousServer(pin: string): string | null {
	try {
		return getProtectedLocalStorage()?.getItem(pin) ?? null;
	} catch {
		return null;
	}
}

/**
 * Сервер не ответил (сеть, срок, сертификат) или ответил, но не как ядро KitsuLAN (чужой сайт, 404,
 * не тот ответ). Сбой сети Connect отдаёт кодом `Unknown` — его не отличить от прочего иначе как так.
 */
function describeFailure(error: unknown): string {
	if (error instanceof ServiceDisabled) return shellText.chooseDisabled;
	if (error instanceof InvalidInstance) return shellText.chooseNotKitsulan;
	if (!(error instanceof ConnectError)) return shellText.chooseUnreachable;
	switch (error.code) {
		case Code.Unknown:
		case Code.Unavailable:
		case Code.DeadlineExceeded:
		case Code.Canceled:
			return shellText.chooseUnreachable;
		default:
			return shellText.chooseNotKitsulan;
	}
}

export function InstanceChooser({
	initial,
	onChoose,
	onCancel,
}: {
	/** Адрес, с которого начать: нынешний сервер места. */
	initial: string | null;
	onChoose: (instanceUrl: string) => void;
	/** Нет — выбор обязателен (первый запуск). */
	onCancel: (() => void) | null;
}) {
	const [value, setValue] = useState(initial ?? '');
	const [step, setStep] = useState<Step>({kind: 'input', error: null});
	const attempt = useRef<AbortController | null>(null);
	const [confirmed, setConfirmed] = useState(false);
	useEffect(() => () => attempt.current?.abort(), []);

	const submit = async (event: FormEvent) => {
		event.preventDefault();
		const input = parseAddress(value);
		if (!input) {
			setStep({kind: 'input', error: shellText.badAddress});
			return;
		}
		attempt.current?.abort();
		const current = new AbortController();
		attempt.current = current;
		setStep({kind: 'checking'});
		setConfirmed(false);
		try {
			const lookup = nativeShell ? (domain: string) => invoke<SrvTarget[]>('instance_srv', {domain}) : undefined;
			const {address, source, info} = await resolveInstance(input, current.signal, probe, lookup);
			if (current.signal.aborted) return;
			const pin = 'kitsulan.discovery.key:' + (input.domain ?? input.base);
			const server = JSON.stringify([address, info.key]);
			const changed = [pin, 'kitsulan.discovery.key:' + address].some((id) => {
				const old = previousServer(id);
				return old !== null && old !== server;
			});
			setStep({kind: 'found', address, source, pin, changed, ...info});
		} catch (error) {
			if (!current.signal.aborted) setStep({kind: 'input', error: describeFailure(error)});
		}
	};

	const accept = () => {
		if (step.kind !== 'found' || (step.changed && !confirmed)) return;
		try {
			const storage = getProtectedLocalStorage();
			const server = JSON.stringify([step.address, step.key]);
			storage?.setItem(step.pin, server);
			storage?.setItem('kitsulan.discovery.key:' + step.address, server);
		} catch {
			// В приватном окне локальное хранилище может быть отключено.
		}
		onChoose(step.address);
	};

	return (
		<div className={styles.backdrop} role="dialog" aria-modal="true" aria-labelledby="instance-chooser-title" onKeyDown={(e) => {if (e.key === 'Escape') onCancel?.();}}>
			{step.kind === 'found' ? (
				<div className={styles.card}>
					<h1 id="instance-chooser-title" className={styles.title}>
						{shellText.chooseTitle}
					</h1>
					<p className={styles.found}>{shellText.chooseFound(step.name)}</p>
					{step.source !== 'direct' && (
						<p className={styles.text}>{shellText.chooseSource} · {step.source === 'srv' ? 'DNS SRV' : '/.well-known/kitsulan'} · {value.trim()}</p>
					)}
					<p className={styles.address}>{step.address}</p>
					{step.changed && <p role="alert" className={styles.error}>{shellText.chooseKeyChanged}</p>}
					<details className={styles.address} open={step.changed}>
						<summary>Ed25519</summary>
						{step.key}
					</details>
					{step.changed && (
						<label className={styles.text}>
							<input type="checkbox" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} /> {shellText.chooseTrustKey}
						</label>
					)}
					{step.setupRequired && <p className={styles.text}>{shellText.chooseFoundSetup}</p>}
					<div className={styles.actions}>
						<button type="button" className={styles.primary} disabled={step.changed && !confirmed} onClick={accept}>
							{shellText.chooseSignIn}
						</button>
						<button
							type="button"
							className={styles.secondary}
							onClick={() => setStep({kind: 'input', error: null})}
						>
							{shellText.chooseOther}
						</button>
					</div>
				</div>
			) : (
				<form className={styles.card} onSubmit={submit}>
					<h1 id="instance-chooser-title" className={styles.title}>
						{shellText.chooseTitle}
					</h1>
					<p className={styles.text}>{shellText.chooseIntro}</p>
					<input
						className={styles.input}
						value={value}
						placeholder="chat.example.org"
						aria-label={shellText.chooseTitle}
						aria-invalid={step.kind === 'input' && step.error !== null}
						autoFocus
						autoCapitalize="none"
						autoCorrect="off"
						spellCheck={false}
						disabled={step.kind === 'checking'}
						onChange={(event) => {
							setValue(event.target.value);
							if (step.kind === 'input' && step.error !== null) setStep({kind: 'input', error: null});
						}}
					/>
					{step.kind === 'input' && step.error !== null && <p className={styles.error}>{step.error}</p>}
					<div className={styles.actions}>
						<button type="submit" className={styles.primary} disabled={step.kind === 'checking'}>
							{step.kind === 'checking' ? shellText.chooseChecking : shellText.chooseContinue}
						</button>
						{onCancel !== null && (
							<button type="button" className={styles.secondary} onClick={onCancel}>
								{shellText.chooseCancel}
							</button>
						)}
					</div>
					<ReleaseLan />
				</form>
			)}
		</div>
	);
}
