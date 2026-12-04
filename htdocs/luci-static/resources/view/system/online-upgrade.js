'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require dom';

var SCRIPT = '/usr/bin/online-upgrade.sh';

function parseKV(text) {
	var out = {};
	(text || '').split('\n').forEach(function(line) {
		var i = line.indexOf('=');
		if (i > 0)
			out[line.substring(0, i)] = line.substring(i + 1);
	});
	return out;
}

function errorOf(res) {
	var text = ((res.stdout || '') + '\n' + (res.stderr || '')).trim();
	var m = text.match(/ERROR: (.*)/);
	return m ? m[1] : text;
}

return view.extend({
	pollTimer: null,

	load: function() {
		return L.resolveDefault(fs.exec(SCRIPT, [ 'status' ]), {});
	},

	setBusy: function(busy) {
		[ 'ou-check', 'ou-upgrade', 'ou-force' ].forEach(function(id) {
			var btn = document.getElementById(id);
			if (btn)
				btn.disabled = busy;
		});
	},

	showResult: function(info) {
		var box = document.getElementById('ou-result');
		var upgrade = document.getElementById('ou-upgrade');
		var verdict;

		switch (info.result) {
		case 'newer':
			verdict = E('strong', { 'style': 'color:#2e7d32' }, _('A newer build is available.'));
			break;
		case 'same':
			verdict = E('span', {}, _('You are running the latest build.'));
			break;
		case 'older':
			verdict = E('span', {}, _('The release is older than the running build.'));
			break;
		default:
			verdict = E('span', {}, _('The running build date is unknown; compare the dates yourself.'));
		}

		dom.content(box, [
			E('table', { 'class': 'table' }, [
				[ _('Router'), info.board ],
				[ _('Running build'), info.current || '?' ],
				[ _('Latest build'), info.latest || '?' ],
				[ _('Release'), info.release ],
				[ _('File'), info.file ],
				[ _('Size'), '%1024.1mB'.format(+info.size || 0) ],
				[ _('SHA-256'), E('code', {}, info.sha256) ]
			].map(function(row) {
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'width': '25%' }, row[0]),
					E('td', { 'class': 'td left' }, row[1])
				]);
			})),
			E('p', {}, verdict)
		]);

		upgrade.style.display = (info.result === 'newer' || info.result === 'unknown') ? '' : 'none';
	},

	handleCheck: function() {
		var self = this;
		var box = document.getElementById('ou-result');

		this.setBusy(true);
		dom.content(box, E('p', { 'class': 'spinning' }, _('Checking GitHub…')));

		return fs.exec(SCRIPT, [ 'check' ]).then(function(res) {
			if (res.code !== 0)
				throw new Error(errorOf(res));
			self.showResult(parseKV(res.stdout));
		}).catch(function(err) {
			dom.content(box, E('p', { 'style': 'color:#c62828' }, _('Check failed: %s').format(err.message)));
		}).finally(function() {
			self.setBusy(false);
		});
	},

	handleUpgrade: function(force) {
		var self = this;
		var msg = force
			? _('Flash the latest build even though it is not newer? Settings are kept. Do not power off the router.')
			: _('Download, verify and flash the latest build now? Settings are kept. Do not power off the router.');

		if (!confirm(msg))
			return;

		this.setBusy(true);
		return fs.exec(SCRIPT, force ? [ 'start', 'force' ] : [ 'start' ]).then(function(res) {
			if (res.code !== 0)
				throw new Error(errorOf(res));
			self.startPolling();
		}).catch(function(err) {
			ui.addNotification(null, E('p', _('Could not start the upgrade: %s').format(err.message)), 'error');
			self.setBusy(false);
		});
	},

	startPolling: function() {
		var self = this;
		var logEl = document.getElementById('ou-log');
		var stateEl = document.getElementById('ou-state');
		var labels = {
			starting: _('Starting…'),
			checking: _('Checking GitHub…'),
			downloading: _('Downloading firmware…'),
			verifying: _('Verifying SHA-256 and image…'),
			flashing: _('Flashing. The router will reboot.')
		};

		var lastStatus = '', misses = 0;

		logEl.style.display = '';
		if (this.pollTimer)
			clearInterval(this.pollTimer);

		this.pollTimer = setInterval(function() {
			Promise.all([
				L.resolveDefault(fs.exec(SCRIPT, [ 'status' ]), null),
				L.resolveDefault(fs.exec(SCRIPT, [ 'log' ]), null)
			]).then(function(r) {
				var status = r[0] ? (r[0].stdout || '').trim() : '';
				if (r[1])
					logEl.textContent = r[1].stdout || '';

				/* sysupgrade stops the web server; if the router stops answering
				 * after the image was verified, it is flashing */
				if (!r[0]) {
					if (++misses >= 3 && (lastStatus === 'verifying' || lastStatus === 'flashing')) {
						clearInterval(self.pollTimer);
						stateEl.textContent = labels.flashing;
						ui.awaitReconnect();
					}
					return;
				}
				misses = 0;
				lastStatus = status;

				if (status.indexOf('failed:') === 0) {
					clearInterval(self.pollTimer);
					stateEl.textContent = _('Upgrade failed: %s').format(status.substring(7));
					stateEl.style.color = '#c62828';
					self.setBusy(false);
				}
				else if (status === 'flashing') {
					clearInterval(self.pollTimer);
					stateEl.textContent = labels.flashing;
					ui.awaitReconnect();
				}
				else {
					stateEl.textContent = labels[status] || status;
				}
			});
		}, 2000);
	},

	render: function(statusRes) {
		var m, s, o;
		var running = statusRes && /^(starting|checking|downloading|verifying)$/.test((statusRes.stdout || '').trim());

		m = new form.Map('online-upgrade', _('Online Upgrade'),
			_('Upgrades this router to the newest firmware from your GitHub releases. Every download is checked against the SHA-256 digest that GitHub publishes, and against sysupgrade, before anything is flashed.'));

		s = m.section(form.NamedSection, 'settings', 'online-upgrade', _('Firmware source'));

		o = s.option(form.Value, 'repo', _('GitHub repository'), _('owner/name, for example legon752/OpenWRT-CI'));
		o.placeholder = 'legon752/OpenWRT-CI';
		o.validate = function(id, v) {
			return (v === '' || /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(v)) ? true : _('Expecting owner/name');
		};

		o = s.option(form.Value, 'tag', _('Release tag'), _('Leave empty to use the newest release that contains a file for this router.'));
		o.validate = function(id, v) {
			return (v === '' || /^[A-Za-z0-9_.+-]+$/.test(v)) ? true : _('Invalid tag');
		};

		o = s.option(form.Value, 'firmware_pattern', _('Firmware file pattern'), _('Leave empty to pick this router\'s sysupgrade image automatically.'));
		o.placeholder = _('automatic');

		o = s.option(form.Value, 'proxy', _('Download proxy'), _('Optional, e.g. https://example.com/. Only the firmware download goes through it, and the SHA-256 check still applies.'));
		o.validate = function(id, v) {
			return (v === '' || /^https:\/\/[A-Za-z0-9.-]+(:[0-9]+)?\/[A-Za-z0-9._~\/-]*$/.test(v)) ? true : _('Expecting an https:// URL ending with /');
		};

		o = s.option(form.Flag, 'keep_config', _('Keep settings'), _('Unchecking this resets the router to defaults after flashing.'));
		o.default = '1';
		o.rmempty = false;

		return m.render().then(L.bind(function(mapEl) {
			var panel = E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Upgrade')),
				E('div', { 'class': 'cbi-section-descr' }, _('Save your settings above before checking. For an extra safety copy, download a backup under System → Backup / Flash Firmware first.')),
				E('div', { 'id': 'ou-result' }, E('p', {}, _('Press "Check for updates" to look for a newer build.'))),
				E('div', { 'class': 'cbi-page-actions', 'style': 'text-align:left' }, [
					E('button', { 'id': 'ou-check', 'class': 'btn cbi-button-action', 'click': ui.createHandlerFn(this, 'handleCheck') }, _('Check for updates')),
					' ',
					E('button', { 'id': 'ou-upgrade', 'class': 'btn cbi-button-positive', 'style': 'display:none', 'click': ui.createHandlerFn(this, 'handleUpgrade', false) }, _('Upgrade now')),
					' ',
					E('button', { 'id': 'ou-force', 'class': 'btn cbi-button-negative', 'click': ui.createHandlerFn(this, 'handleUpgrade', true) }, _('Force reinstall'))
				]),
				E('p', { 'id': 'ou-state', 'style': 'font-weight:bold' }),
				E('pre', { 'id': 'ou-log', 'style': 'display:none;max-height:300px;overflow:auto;white-space:pre-wrap' })
			]);

			if (running)
				window.setTimeout(L.bind(function() {
					this.setBusy(true);
					this.startPolling();
				}, this), 0);

			return E([], [ mapEl, panel ]);
		}, this));
	}
});
