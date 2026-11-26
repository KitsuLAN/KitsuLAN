// SPDX-License-Identifier: AGPL-3.0-or-later
// Все маршруты моста — явным списком: раздел добавляется сюда, а не регистрируется сам.

import {AUTH_ROUTES} from '@app/kitsulan/rest/AuthRoutes';
import {MESSAGE_ROUTES} from '@app/kitsulan/rest/MessageRoutes';
import type {Route} from '@app/kitsulan/rest/RestBridge';

export const ROUTES: ReadonlyArray<Route> = [...AUTH_ROUTES, ...MESSAGE_ROUTES];
