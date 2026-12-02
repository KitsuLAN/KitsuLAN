// SPDX-License-Identifier: AGPL-3.0-or-later
// Экран «Адрес сервера» оболочки (Р320, Р330). В приложении Tauri клиент внутри приложения, у адреса
// страницы своего инстанса нет: при первом запуске человек вводит адрес сервера. Тот же экран — по
// «Сменить сервер» на экране входа окна. Адрес проверяется описанием инстанса (`GetInstanceInfo`):
// человек видит имя сервера и подтверждает, что входит именно туда.

import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import styles from '@app/kitsulan/shell/InstanceChooser.module.css';
import {instanceAddress} from '@app/kitsulan/shell/InstanceColumn';
import {shellText} from '@app/kitsulan/shell/ShellText';
import {Code, ConnectError} from '@connectrpc/connect';
import {type FormEvent, useEffect, useRef, useState} from 'react';

type Step =
	| {readonly kind: 'input'; readonly error: string | null}
	| {readonly kind: 'checking'}
	| {readonly kind: 'found'; readonly address: string; readonly name: string; readonly setupRequired: boolean};

/**
 * Сервер не ответил (сеть, срок, сертификат) или ответил, но не как ядро KitsuLAN (чужой сайт, 404,
 * не тот ответ). Сбой сети Connect отдаёт кодом `Unknown` — его не отличить от прочего иначе как так.
 */
function describeFailure(error: unknown): string {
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
	const attempt = useRef(0);
	useEffect(() => () => void (attempt.current += 1), []);

	const submit = async (event: FormEvent) => {
		event.preventDefault();
		const address = instanceAddress(value);
		if (address === null) {
			setStep({kind: 'input', error: shellText.badAddress});
			return;
		}
		const current = ++attempt.current;
		setStep({kind: 'checking'});
		try {
			const info = await createKitsulanApi(address).instance.getInstanceInfo({}, {timeoutMs: 10_000});
			if (current !== attempt.current) return;
			const name = info.instance?.name.trim() || new URL(address).host;
			setStep({kind: 'found', address, name, setupRequired: info.setupRequired});
		} catch (error) {
			if (current !== attempt.current) return;
			setStep({kind: 'input', error: describeFailure(error)});
		}
	};

	return (
		<div className={styles.backdrop} role="dialog" aria-modal="true" aria-labelledby="instance-chooser-title">
			{step.kind === 'found' ? (
				<div className={styles.card}>
					<h1 id="instance-chooser-title" className={styles.title}>
						{shellText.chooseTitle}
					</h1>
					<p className={styles.found}>{shellText.chooseFound(step.name)}</p>
					<p className={styles.address}>{step.address}</p>
					{step.setupRequired && <p className={styles.text}>{shellText.chooseFoundSetup}</p>}
					<div className={styles.actions}>
						<button type="button" className={styles.primary} autoFocus onClick={() => onChoose(step.address)}>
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
				</form>
			)}
		</div>
	);
}
