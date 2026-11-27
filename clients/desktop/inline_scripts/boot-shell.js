(() => {
	const RESTORE_GRACE_MS = 1500;
	/* {{KITSULAN_BOOT_LAYOUT}} */
	const paint = () => {
		// KitsuLAN: верхнее окно — оболочка с колонкой инстансов, заставку Fluxer рисует каждое её окно
		// само (Ш5.3д, Р109).
		if (window.self === window.top) return;
		try {
			var LS = localStorage,
				root = document.getElementById('root');
			if (!root) return;
			var P = location.pathname,
				UAM = /iPad|iPhone|iPod|Android/i.test(navigator.userAgent || ''),
				MO = UAM || window.innerWidth < 640;
			var HO = /^#(?:.*&)?handoff=/.test(location.hash) && /^\/(?:app|channels\/@(?:me|start))?$/.test(P);
			if (HO) P = '/channels/@me';
			var rem = parseFloat(getComputedStyle(document.documentElement).fontSize) / 16;
			if (!(rem > 0)) rem = 1;
			function n(v, a, b) {
				var x = typeof v === 'number' && isFinite(v) ? v : a;
				return x < a ? a : x > b ? b : x;
			}
			function RX(p) {
				return Math.round((p / 16) * 1e5) / 1e5 + 'rem';
			}
			function JS(k) {
				var v = LS.getItem(k);
				if (!v) return null;
				try {
					return JSON.parse(v);
				} catch {
					return null;
				}
			}
			function ACAT(p) {
				if (p === '/register') return 'register';
				if (/^\/channels\/@(start|checkout)(\/|$)/.test(p)) return null;
				if (
					p === '/' ||
					p === '/app' ||
					p === '/login' ||
					p.indexOf('/channels/') === 0 ||
					p === '/bookmarks' ||
					p === '/mentions' ||
					p === '/notifications' ||
					p === '/you'
				)
					return 'login';
				var m = /^\/(invite|gift|theme)\/[^/]+(\/login)?\/?$/.exec(p);
				if (m) return m[1] + (m[2] ? '-login' : '');
				m = /^\/(forgot|reset|verify|authorize-ip|wasntme)(\/|$)/.exec(p);
				return m ? m[1] : null;
			}
			function AUTH() {
				var c = ACAT(P);
				if (c == null) return null;
				var a = JS('fluxer:ui:auth-shell-hint'),
					e = a && a.v === 2 && a.c && typeof a.c === 'object' ? a.c[c] : null;
				var host = location.hostname || '',
					pk =
						c === 'login' &&
						typeof window.PublicKeyCredential === 'function' &&
						host.split('.').length >= 2 &&
						!/^[\d.]+$/.test(host) &&
						host.indexOf(':') < 0,
					lr = c === 'login' ? (pk ? 3 : 2) : -1;
				var wide = !MO && typeof window.matchMedia === 'function' && window.matchMedia('(min-width:55rem)').matches,
					split = wide && !document.querySelector('meta[name="fluxer-auth-card"][content="narrow"]');
				if (e && (e.mo === 1) === MO && (e.k === 'card' || e.k === 'full') && typeof e.h === 'number' && e.h > 0)
					return {c: c, k: e.k, h: n(e.h, 48, 4000), w: n(e.w, 0, 1200), r: lr, s: e.s === 1 && wide, src: 'hint'};
				if (c === 'login' && !MO && document.documentElement.classList.contains('platform-native'))
					return {c: c, k: 'full', h: 0, w: 0, r: -1, s: false, src: 'default'};
				var bh = (h) => (MO ? h + 64 : split ? Math.max(h, 448) : h + 44);
				if (c === 'login')
					return {c: c, k: 'card', h: bh((MO ? 132 : 214) + (pk ? 46 : 0)), w: 0, r: lr, s: split, src: 'default'};
				if (c === 'register') return {c: c, k: 'card', h: bh(MO ? 592 : 674), w: 0, r: -1, s: split, src: 'default'};
				return {c: c, k: 'card', h: bh(MO ? 320 : 402), w: 0, r: -1, s: split, src: 'default'};
			}
			function WW() {
				var t = {
					ar: 'مرحبا',
					be: 'Вітаем',
					bg: 'Добре дошли',
					bn: 'স্বাগতম',
					ca: 'Benvingut',
					cs: 'Vítejte',
					da: 'Velkommen',
					de: 'Willkommen',
					el: 'Καλώς ήρθατε',
					'en-GB': 'Welcome',
					'en-US': 'Welcome',
					'es-ES': 'Bienvenido',
					'es-419': 'Bienvenido',
					fi: 'Tervetuloa',
					fil: 'Maligayang pagdating',
					fr: 'Bienvenue',
					he: 'ברוכים הבאים',
					hi: 'स्वागत है',
					hr: 'Dobrodošli',
					hu: 'Üdvözöljük',
					id: 'Selamat datang',
					it: 'Benvenuto',
					ja: 'ようこそ',
					ko: '환영합니다',
					lt: 'Sveiki',
					lv: 'Laipni lūdzam',
					nl: 'Welkom',
					no: 'Velkommen',
					pl: 'Witaj',
					'pt-BR': 'Boas-vindas',
					'pt-PT': 'Boas-vindas',
					ro: 'Bine ați venit',
					ru: 'Добро пожаловать',
					sk: 'Vitajte',
					sl: 'Dobrodošli',
					sq: 'Mirë se vini',
					'sv-SE': 'Välkommen',
					th: 'ยินดีต้อนรับ',
					tok: 'kama pona',
					tr: 'Hoş geldiniz',
					uk: 'Ласкаво просимо',
					vi: 'Chào mừng',
					'zh-CN': '欢迎',
					'zh-TW': '歡迎',
				};
				var l = [LS.getItem('locale')].concat(
						navigator.languages && navigator.languages.length ? navigator.languages : [navigator.language],
					),
					i,
					c,
					k;
				for (i = 0; i < l.length; i++) {
					c = String(l[i] || '')
						.replace(/"/g, '')
						.replace('_', '-')
						.toLowerCase();
					if (!c) continue;
					for (k in t) if (k.toLowerCase() === c) return t[k];
					c = c.split('-')[0];
					for (k in t) if (k.split('-')[0].toLowerCase() === c) return t[k];
				}
				return t['en-US'];
			}
			function AUTHM(au) {
				var BC = 'fluxer-boot-',
					E = '</div>',
					B = (s, c) => '<div class="' + BC + 'block' + (c || '') + '" style="' + s + '"></div>',
					i,
					body = '';
				var head =
					'<div id="fluxer-boot-shell" class="' +
					BC +
					'auth" aria-hidden="true" data-auth="' +
					au.k +
					'" data-mobile="' +
					(MO ? 1 : 0) +
					'" data-hint="' +
					au.src +
					'" data-category="' +
					au.c +
					'" data-height="' +
					au.h +
					'">';
				if (au.k === 'full') {
					return (
						head +
						'<div class="' +
						BC +
						'auth-full"><div class="' +
						BC +
						'auth-word"><div class="' +
						BC +
						'auth-wtext">' +
						WW() +
						E +
						E +
						'<div class="' +
						BC +
						'auth-foot">' +
						B('width:10rem;height:2.25rem;', ' ' + BC + 'rm') +
						E +
						E +
						E
					);
				}
				var pad = MO
						? 64
						: (Math.max(32 * rem, Math.min(0.04 * window.innerWidth, 44 * rem)) * 2) / rem + 2 + (au.s ? 0 : 44),
					rows = au.r > 0 ? au.r : Math.max(1, Math.min(12, Math.floor((au.h - pad - 40) / 46)));
				head = head.slice(0, -1) + ' data-rows="' + rows + '">';
				body +=
					'<div class="' +
					BC +
					'auth-title">' +
					B('width:' + (au.c === 'register' ? '11rem' : '8.5rem') + ';height:1.125rem;', ' ' + BC + 'rp ' + BC + 's') +
					E +
					'<div class="' +
					BC +
					'auth-list">';
				for (i = 0; i < rows; i++)
					body += B(
						'width:100%;height:2.25rem;',
						' ' + BC + 'rm' + (i === 0 ? ' ' + BC + 'auth-primary' : ' ' + BC + 'm'),
					);
				body += E;
				var hs = 'height:' + RX(au.h) + ';';
				if (MO)
					return (
						head +
						'<div class="' +
						BC +
						'auth-mobile"><div class="' +
						BC +
						'auth-mmain" style="' +
						hs +
						'"><div class="' +
						BC +
						'auth-mbrand">' +
						E +
						body +
						E +
						E +
						E
					);
				return (
					head +
					'<div class="' +
					BC +
					'auth-center"><div class="' +
					BC +
					'auth-cont"><div class="' +
					BC +
					'auth-card" data-split="' +
					(au.s ? 1 : 0) +
					'" style="' +
					hs +
					(au.w > 0 ? 'max-width:' + RX(au.w) + ';' : '') +
					'"><div class="' +
					BC +
					'auth-brand">' +
					E +
					'<div class="' +
					BC +
					'auth-form">' +
					body +
					E +
					E +
					E +
					E +
					E
				);
			}
			var h = null,
				au = null;
			var BS = document.documentElement.getAttribute('data-boot-session');
			var SM = LS.getItem('fluxer:gateway:preboot:session');
			function SV(k) {
				var v = LS.getItem(k);
				return !!v && v !== 'undefined' && v !== 'null';
			}
			// KitsuLAN: окно аккаунта — пустые регионы по раскладке (Ш5.4в3, Р166): тот же решатель и правила
			// маршрутов, что у окна и скелета React; код собирается из src/kitsulan/layout/BootLayout.ts.
			if (HO || (BS !== '0' && (BS === '1' || SM === '1' || (SM === null && SV('token') && SV('userId')))))
				h = KitsulanBootLayout.windowHtml(P, MO);
			else {
				au = AUTH();
				var TC = document.documentElement.classList,
					TL = Array.prototype.slice.call(TC),
					ti;
				for (ti = 0; ti < TL.length; ti++) if (TL[ti].indexOf('theme-') === 0) TC.remove(TL[ti]);
			}
			if (h == null && au == null) return;
			var tpl = document.createElement('template');
			tpl.innerHTML =
				h != null
					? '<div id="fluxer-boot-shell" aria-hidden="true" data-mobile="' + (MO ? 1 : 0) + '" data-hint="layout">' + h + '</div>'
					: AUTHM(au);
			root.appendChild(tpl.content);
			var shell = root.firstChild,
				timer = 0,
				obs = null,
				parsed = false;
			var stop = () => {
				window.removeEventListener('error', onError, true);
				document.removeEventListener('DOMContentLoaded', onParsed, true);
				if (timer) {
					clearTimeout(timer);
					timer = 0;
				}
				if (obs) {
					obs.disconnect();
					obs = null;
				}
			};
			var drop = () => {
				var el = document.getElementById('fluxer-boot-shell');
				if (el && el.parentNode) el.parentNode.removeChild(el);
				stop();
			};
			var onParsed = () => {
				parsed = true;
			};
			var onError = (ev) => {
				var t = ev && ev.target;
				if (parsed || !t) return;
				if (t.tagName !== 'SCRIPT' && !(t.tagName === 'LINK' && t.rel === 'stylesheet')) return;
				drop();
			};
			window.addEventListener('error', onError, true);
			document.addEventListener('DOMContentLoaded', onParsed, true);
			timer = setTimeout(drop, 60000);
			if (window.MutationObserver) {
				obs = new MutationObserver(() => {
					if (!root.contains(shell)) stop();
				});
				obs.observe(root, {childList: true});
			}
			if (window.electron && window.electron.notifyFirstContentPainted) window.electron.notifyFirstContentPainted();
		} catch {}
	};
	if (document.documentElement.getAttribute('data-boot-state') !== 'expected') {
		paint();
		return;
	}
	if (location.protocol === 'fluxer-app:') {
		return;
	}
	setTimeout(() => {
		const root = document.getElementById('root');
		if (root && !root.firstChild && !document.getElementById('{{BOOT_FRAME_ELEMENT_ID}}')) {
			paint();
		}
	}, RESTORE_GRACE_MS);
})();
