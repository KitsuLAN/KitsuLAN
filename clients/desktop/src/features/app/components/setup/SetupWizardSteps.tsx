// SPDX-License-Identifier: AGPL-3.0-or-later

import styles from '@app/features/app/components/setup/SelfHostedSetupWizardGate.module.css';

interface StepHeaderProps {
	title: string;
	body?: string;
}

export const StepHeader = ({title, body}: StepHeaderProps) => (
	<div className={styles.stepHeader} data-flx="app.self-hosted-setup-wizard-gate.step-header">
		<h1
			className={styles.title}
			tabIndex={-1}
			data-step-focus="true"
			data-flx="app.self-hosted-setup-wizard-gate.title"
		>
			{title}
		</h1>
		{body && (
			<p className={styles.body} data-flx="app.self-hosted-setup-wizard-gate.body">
				{body}
			</p>
		)}
	</div>
);
