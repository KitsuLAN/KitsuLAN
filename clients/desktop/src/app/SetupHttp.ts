// SPDX-License-Identifier: AGPL-3.0-or-later

import SudoPrompt from '@app/features/auth/state/SudoPrompt';
import GatewaySessions from '@app/features/gateway/transport/GatewaySessionPool';
import {startApiAttachmentDesktopAuthorization} from '@app/features/messaging/state/ApiAttachmentDesktopAuthorization';
import SessionManager from '@app/features/platform/state/AuthSession';
import {http} from '@app/features/platform/transport/RestTransport';
import {kitsulanGateway} from '@app/kitsulan/gateway/KitsulanGatewaySocket';
import {installBridgeGateway} from '@app/kitsulan/rest';

export function setupHttp(): void {
	http.installAuth(() => SessionManager.token);
	// KitsuLAN: мосту REST — шлюз той же учётной записи, что и токен (история сообщает ядру свой pts).
	installBridgeGateway(() => kitsulanGateway(GatewaySessions.foregroundConnection.socket));
	SudoPrompt.init();
	startApiAttachmentDesktopAuthorization();
}
