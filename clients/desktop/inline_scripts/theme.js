(() => {
	try {
		const root = document.documentElement;
		if (document.hasFocus()) {
			root.classList.add('window-focused');
		}
		const theme = localStorage.getItem('theme');
		if (theme) {
			root.classList.add(`theme-${theme}`);
		}
		const fontKey = 'fluxer:appearance:app-font-preboot';
		const platform = navigator.userAgentData?.platform || navigator.platform || '';
		const applyFont = (value) => {
			root.classList.toggle('system-font', value === 'system' || (value !== 'fluxer_sans' && /^win/i.test(platform)));
		};
		applyFont(localStorage.getItem(fontKey));
		// The outer KitsuLAN tab shell has no MobX stores. Its account frames write the mirror.
		if (window === window.top) {
			window.addEventListener('storage', (event) => {
				if (event.key === fontKey) applyFont(event.newValue);
			});
		}
	} catch {}
})();
