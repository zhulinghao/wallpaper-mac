const PAGE_SIZE = 48;
const LOCKSCREEN_TARGET = '__lockscreen__';

const appState = {
    displays: [],
    current: {},
    lockScreen: null,
    lockScreenBusy: false,
    playback: {
        userPaused: false,
        effectivelyPaused: false,
        systemPauseReasons: [],
        globalMuted: true
    },
    settings: {
        paused: false,
        globalMuted: true,
        pauseOnBattery: true,
        pauseOnScreenLock: true,
        launchAtLogin: false,
        hideDockIcon: false,
        interactiveHtml: false
    },
    cacheStats: null,
    dashboardVisible: true,

    // Modal context
    historyTargetDisplayId: null,
    historyItems: [],
    historyQuery: '',

    onlineTargetDisplayId: null,
    onlineItems: [],
    onlineFiltered: [],
    onlineRenderedCount: 0,
    onlineCategory: '全部',
    onlineTypeFilter: 'all',
    onlineQuery: '',
    onlineObserver: null,
    activeDownloads: new Map(), // downloadId -> { element, progressFill, progressText }

    urlTargetDisplayId: null
};

// --- Utilities ---

function formatBytes(bytes) {
    const num = Number(bytes);
    if (!Number.isFinite(num) || num <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    const exp = Math.min(Math.floor(Math.log(num) / Math.log(1024)), units.length - 1);
    const val = num / (1024 ** exp);
    return `${val >= 100 || exp === 0 ? val.toFixed(0) : val.toFixed(1)} ${units[exp]}`;
}

function formatTime(ts) {
    if (!ts) return '';
    try {
        return new Date(ts).toLocaleString('zh-CN', {
            month: '2-digit',
            day: '2-digit',
            hour: '2-digit',
            minute: '2-digit'
        });
    } catch {
        return '';
    }
}

function typeLabel(type, pathStr = '') {
    if (type === 'video') return '视频';
    if (type === 'html') return /^https?:\/\//i.test(pathStr) ? '网页' : 'HTML';
    return '图片';
}

function showToast(message, variant = 'info', duration = 3000) {
    const container = document.getElementById('toast-container');
    const toast = document.createElement('div');
    toast.className = `toast ${variant}`;
    toast.textContent = message;
    container.appendChild(toast);

    setTimeout(() => {
        toast.style.opacity = '0';
        toast.style.transform = 'translateY(6px)';
        toast.style.transition = 'opacity 0.2s ease, transform 0.2s ease';
        setTimeout(() => toast.remove(), 220);
    }, duration);
}

function showConfirm({ title = '确认操作', message = '', confirmText = '确定', danger = true }) {
    return new Promise((resolve) => {
        const modal = document.getElementById('confirm-modal');
        const titleEl = document.getElementById('confirm-title');
        const msgEl = document.getElementById('confirm-message');
        const okBtn = document.getElementById('confirm-ok');
        const cancelBtn = document.getElementById('confirm-cancel');
        const closeX = document.getElementById('confirm-close-x');

        titleEl.textContent = title;
        msgEl.textContent = message;
        okBtn.textContent = confirmText;
        okBtn.className = danger ? 'btn danger' : 'btn primary';

        const cleanup = (result) => {
            okBtn.onclick = null;
            cancelBtn.onclick = null;
            closeX.onclick = null;
            modal.oncancel = null;
            if (modal.open) modal.close();
            resolve(result);
        };

        okBtn.onclick = () => cleanup(true);
        cancelBtn.onclick = () => cleanup(false);
        closeX.onclick = () => cleanup(false);
        modal.oncancel = (e) => {
            e.preventDefault();
            cleanup(false);
        };

        if (!modal.open) {
            modal.showModal();
        }
    });
}

function openDialogSafe(modal) {
    if (modal && !modal.open) {
        modal.showModal();
    }
}

function closeDialogSafe(modal) {
    if (modal && modal.open) {
        modal.close();
    }
}

// --- Topbar & Playback Sync ---

function syncTopbarControls() {
    const pill = document.getElementById('status-pill');
    const statusText = document.getElementById('status-text');
    const pauseBtn = document.getElementById('btn-toggle-pause');
    const iconPause = document.getElementById('icon-pause');
    const labelPause = document.getElementById('label-pause');
    const muteBtn = document.getElementById('btn-toggle-mute');
    const iconMute = document.getElementById('icon-mute');
    const labelMute = document.getElementById('label-mute');

    const { effectivelyPaused, userPaused, systemPauseReasons, globalMuted } = appState.playback;

    pill.classList.toggle('paused', effectivelyPaused);
    pill.classList.toggle('running', !effectivelyPaused);

    if (effectivelyPaused) {
        if (userPaused) {
            statusText.textContent = '已手动暂停';
        } else if (systemPauseReasons.includes('on-battery')) {
            statusText.textContent = '电池节能暂停中';
        } else if (systemPauseReasons.includes('screen-locked') || systemPauseReasons.includes('suspended')) {
            statusText.textContent = '锁屏/休眠暂停';
        } else {
            statusText.textContent = '已暂停';
        }
        iconPause.textContent = '▶';
        labelPause.textContent = '恢复';
        pauseBtn.classList.add('active');
    } else {
        statusText.textContent = '运行中';
        iconPause.textContent = '⏸';
        labelPause.textContent = '暂停';
        pauseBtn.classList.remove('active');
    }

    if (globalMuted) {
        iconMute.textContent = '🔇';
        labelMute.textContent = '已静音';
        muteBtn.classList.remove('active');
    } else {
        iconMute.textContent = '🔊';
        labelMute.textContent = '有声模式';
        muteBtn.classList.add('active');
    }

    syncPreviewVideoPlayback();
    syncMutedHints();
}

function syncPreviewVideoPlayback() {
    const shouldPlay = appState.dashboardVisible && !appState.playback.effectivelyPaused;
    document.querySelectorAll('.preview-box video').forEach((video) => {
        if (shouldPlay) {
            video.play().catch(() => {});
        } else if (!video.paused) {
            video.pause();
        }
    });
}

function syncMutedHints() {
    document.querySelectorAll('.muted-hint').forEach((el) => {
        el.style.display = appState.playback.globalMuted ? 'inline' : 'none';
    });
}

// --- Display Rendering ---

function renderPreviewContent(box, entry) {
    box.innerHTML = '';

    if (!entry || !entry.path) {
        const placeholder = document.createElement('div');
        placeholder.className = 'preview-placeholder';
        placeholder.textContent = '系统默认壁纸';
        box.appendChild(placeholder);
        return;
    }

    const badge = document.createElement('span');
    if (!entry.exists) {
        badge.className = 'preview-badge missing';
        badge.textContent = '文件丢失';
        box.appendChild(badge);

        const placeholder = document.createElement('div');
        placeholder.className = 'preview-placeholder';
        placeholder.textContent = '找不到原始文件';
        box.appendChild(placeholder);
        return;
    }

    badge.className = `preview-badge ${entry.type}`;
    badge.textContent = typeLabel(entry.type, entry.path);
    box.appendChild(badge);

    if (entry.type === 'image') {
        const img = document.createElement('img');
        img.src = entry.mediaUrl;
        img.className = 'preview-media';
        img.style.objectFit = entry.fit || 'cover';
        img.alt = entry.title || '';
        box.appendChild(img);
    } else if (entry.type === 'video') {
        const vid = document.createElement('video');
        vid.src = entry.mediaUrl;
        vid.className = 'preview-media';
        vid.style.objectFit = entry.fit || 'cover';
        vid.muted = true;
        vid.loop = true;
        vid.playsInline = true;
        vid.playbackRate = entry.playbackRate || 1;
        if (appState.dashboardVisible && !appState.playback.effectivelyPaused) {
            vid.autoplay = true;
        }
        box.appendChild(vid);
    } else if (entry.type === 'html') {
        const wrapper = document.createElement('div');
        wrapper.style.width = '100%';
        wrapper.style.height = '100%';
        wrapper.style.overflow = 'hidden';
        wrapper.style.position = 'relative';

        const iframe = document.createElement('iframe');
        iframe.src = entry.mediaUrl;
        iframe.sandbox = 'allow-scripts allow-same-origin';
        iframe.style.border = 'none';
        iframe.style.position = 'absolute';
        iframe.style.top = '0';
        iframe.style.left = '0';
        iframe.style.width = '1920px';
        iframe.style.height = '1080px';
        iframe.style.transform = 'scale(0.1)'; // 192 / 1920 = 0.1 exact 16:9 fit
        iframe.style.transformOrigin = '0 0';
        iframe.style.pointerEvents = 'none';

        wrapper.appendChild(iframe);
        box.appendChild(wrapper);
    }
}

function createDisplayOptionsBar(display, entry) {
    const bar = document.createElement('div');
    bar.className = 'display-options';

    const left = document.createElement('div');
    left.className = 'options-left';

    // Fit mode selector (for image and video)
    if (entry.type === 'image' || entry.type === 'video') {
        const fitGroup = document.createElement('div');
        fitGroup.className = 'option-group';

        const fitLabel = document.createElement('span');
        fitLabel.textContent = '缩放模式';
        fitGroup.appendChild(fitLabel);

        const seg = document.createElement('div');
        seg.className = 'segmented';

        const modes = [
            { value: 'cover', label: '填充' },
            { value: 'contain', label: '适应' },
            { value: 'fill', label: '拉伸' }
        ];

        modes.forEach((m) => {
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = `seg-btn${(entry.fit || 'cover') === m.value ? ' active' : ''}`;
            btn.textContent = m.label;
            btn.onclick = async () => {
                const updated = await window.electronAPI.updateWallpaperOptions(display.id, { fit: m.value });
                if (updated) {
                    appState.current[display.id] = updated;
                    renderDisplays();
                }
            };
            seg.appendChild(btn);
        });

        fitGroup.appendChild(seg);
        left.appendChild(fitGroup);
    }

    // Video audio & speed controls
    if (entry.type === 'video') {
        const volGroup = document.createElement('div');
        volGroup.className = 'option-group';

        const volLabel = document.createElement('span');
        volLabel.textContent = '音量';

        const slider = document.createElement('input');
        slider.type = 'range';
        slider.min = '0';
        slider.max = '100';
        slider.value = String(Math.round((entry.volume || 0) * 100));
        slider.className = 'volume-slider';

        const volValue = document.createElement('span');
        volValue.textContent = `${slider.value}%`;

        slider.oninput = () => {
            volValue.textContent = `${slider.value}%`;
        };
        slider.onchange = async () => {
            const volume = Number(slider.value) / 100;
            const updated = await window.electronAPI.updateWallpaperOptions(display.id, { volume });
            if (updated) {
                appState.current[display.id] = updated;
                if (volume > 0 && appState.playback.globalMuted) {
                    showToast('已调整视频音量，请在顶部取消“已静音”以开启声音', 'info');
                }
            }
        };

        const mutedHint = document.createElement('span');
        mutedHint.className = 'muted-hint';
        mutedHint.textContent = '(全局静音中)';
        mutedHint.style.display = appState.playback.globalMuted ? 'inline' : 'none';

        volGroup.append(volLabel, slider, volValue, mutedHint);
        left.appendChild(volGroup);

        const rateGroup = document.createElement('div');
        rateGroup.className = 'option-group';
        const rateLabel = document.createElement('span');
        rateLabel.textContent = '倍速';

        const select = document.createElement('select');
        select.className = 'rate-select';
        [0.5, 0.75, 1, 1.25, 1.5, 2].forEach((rate) => {
            const opt = document.createElement('option');
            opt.value = String(rate);
            opt.textContent = `${rate}x`;
            if (Math.abs((entry.playbackRate || 1) - rate) < 0.01) {
                opt.selected = true;
            }
            select.appendChild(opt);
        });
        select.onchange = async () => {
            const playbackRate = Number(select.value);
            const updated = await window.electronAPI.updateWallpaperOptions(display.id, { playbackRate });
            if (updated) {
                appState.current[display.id] = updated;
                const previewVid = document.querySelector(`#preview-${CSS.escape(display.id)} video`);
                if (previewVid) previewVid.playbackRate = playbackRate;
            }
        };

        rateGroup.append(rateLabel, select);
        left.appendChild(rateGroup);
    }

    if (entry.type === 'html') {
        const htmlHint = document.createElement('div');
        htmlHint.className = 'option-group';
        htmlHint.textContent = /^https?:\/\//i.test(entry.path)
            ? '在线网页壁纸 · 可在「设置」中开启桌面鼠标交互'
            : '本地 HTML 项目 · 原位加载以保留同目录 CSS/JS 与静态资源';
        left.appendChild(htmlHint);
    }

    const right = document.createElement('div');
    right.className = 'options-right';

    if (appState.displays.length > 1) {
        const syncAllBtn = document.createElement('button');
        syncAllBtn.type = 'button';
        syncAllBtn.className = 'btn ghost';
        syncAllBtn.textContent = '应用到所有屏幕';
        syncAllBtn.onclick = () => handleApplyToAll(display.id);
        right.appendChild(syncAllBtn);
    }

    const clearBtn = document.createElement('button');
    clearBtn.type = 'button';
    clearBtn.className = 'btn danger-outline';
    clearBtn.textContent = '清除壁纸';
    clearBtn.onclick = () => handleClearWallpaper(display.id);
    right.appendChild(clearBtn);

    bar.append(left, right);
    return bar;
}

function attachDragDropHandlers(card, displayId) {
    let dragDepth = 0;

    card.addEventListener('dragenter', (e) => {
        e.preventDefault();
        dragDepth += 1;
        card.classList.add('drag-over');
    });

    card.addEventListener('dragover', (e) => {
        e.preventDefault();
        if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy';
    });

    card.addEventListener('dragleave', () => {
        dragDepth = Math.max(0, dragDepth - 1);
        if (dragDepth === 0) {
            card.classList.remove('drag-over');
        }
    });

    card.addEventListener('drop', async (e) => {
        e.preventDefault();
        dragDepth = 0;
        card.classList.remove('drag-over');

        const files = e.dataTransfer && e.dataTransfer.files;
        if (!files || files.length === 0) return;

        const file = files[0];
        const filePath = window.electronAPI.getPathForFile(file);
        if (!filePath) {
            showToast('无法识别拖入文件的本地路径', 'error');
            return;
        }

        try {
            const resolved = await window.electronAPI.resolveDroppedFile(filePath);
            const applied = await window.electronAPI.setWallpaper(displayId, resolved.filePath, {
                type: resolved.type
            });
            appState.current[displayId] = applied.entry;
            renderDisplays();
            showToast(`已设置壁纸：${applied.entry.title}`, 'success');
        } catch (err) {
            showToast(err.message || '应用拖入文件失败', 'error');
        }
    });
}

function renderDisplays() {
    const listEl = document.getElementById('display-list');
    const summaryEl = document.getElementById('display-summary');
    listEl.innerHTML = '';

    summaryEl.textContent = `已连接 ${appState.displays.length} 台显示器`;

    if (appState.displays.length === 0) {
        const empty = document.createElement('div');
        empty.className = 'empty-state';
        empty.textContent = '未检测到可用显示器，请点击右上角“刷新屏幕”。';
        listEl.appendChild(empty);
        return;
    }

    appState.displays.forEach((display) => {
        const entry = appState.current[display.id] || null;
        const card = document.createElement('article');
        card.className = 'display-card';

        const dropHint = document.createElement('div');
        dropHint.className = 'drop-hint';
        dropHint.textContent = `释放文件以应用到「${display.label}」`;
        card.appendChild(dropHint);

        const topRow = document.createElement('div');
        topRow.className = 'display-top';

        const leftSec = document.createElement('div');
        leftSec.className = 'display-left';

        const previewBox = document.createElement('div');
        previewBox.className = 'preview-box';
        previewBox.id = `preview-${display.id}`;
        renderPreviewContent(previewBox, entry);

        const info = document.createElement('div');
        info.className = 'display-info';

        const titleRow = document.createElement('div');
        titleRow.className = 'display-title-row';

        const nameEl = document.createElement('span');
        nameEl.className = 'display-name';
        nameEl.textContent = display.label;
        titleRow.appendChild(nameEl);

        if (display.isPrimary) {
            const primaryTag = document.createElement('span');
            primaryTag.className = 'tag tag-primary';
            primaryTag.textContent = '主屏';
            titleRow.appendChild(primaryTag);
        }

        const metaEl = document.createElement('div');
        metaEl.className = 'display-meta';
        const scaleText = display.scaleFactor && display.scaleFactor !== 1 ? ` · ${display.scaleFactor}x` : '';
        metaEl.textContent = `${display.bounds.width} × ${display.bounds.height}${scaleText} · ID ${display.id}`;

        const fileEl = document.createElement('div');
        fileEl.className = `current-file${entry ? ' active' : ''}`;
        if (entry) {
            fileEl.textContent = `当前：${entry.title}`;
            fileEl.title = entry.path;
        } else {
            fileEl.textContent = '当前：未设置（透出系统默认壁纸）';
        }

        info.append(titleRow, metaEl, fileEl);
        leftSec.append(previewBox, info);

        const actions = document.createElement('div');
        actions.className = 'display-actions';

        const mkBtn = (label, cls, handler) => {
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = `btn ${cls}`;
            btn.textContent = label;
            btn.onclick = handler;
            return btn;
        };

        actions.append(
            mkBtn('图片', 'btn-img', () => handleSelectMedia(display.id, 'image')),
            mkBtn('视频', 'btn-vid', () => handleSelectMedia(display.id, 'video')),
            mkBtn('HTML', 'btn-html', () => handleSelectMedia(display.id, 'html')),
            mkBtn('网页 URL', 'btn-url', () => openUrlModal(display.id)),
            mkBtn('历史记录', 'ghost', () => openHistoryModal(display.id)),
            mkBtn('在线图库', 'btn-online', () => openOnlineModal(display.id))
        );

        topRow.append(leftSec, actions);
        card.appendChild(topRow);

        if (entry) {
            card.appendChild(createDisplayOptionsBar(display, entry));
        }

        attachDragDropHandlers(card, display.id);
        listEl.appendChild(card);
    });
}

// --- Wallpaper Actions ---

async function handleSelectMedia(displayId, type) {
    try {
        const filePath = await window.electronAPI.selectMedia(type);
        if (!filePath) return;

        const applied = await window.electronAPI.setWallpaper(displayId, filePath, { type });
        appState.current[displayId] = applied.entry;
        renderDisplays();
        showToast(`已设置壁纸：${applied.entry.title}`, 'success');
    } catch (err) {
        showToast(err.message || '设置壁纸失败', 'error');
    }
}

async function handleApplyToAll(sourceDisplayId) {
    try {
        const results = await window.electronAPI.applyWallpaperToAll(sourceDisplayId);
        Object.assign(appState.current, results);
        renderDisplays();
        showToast('已同步壁纸到全部显示器', 'success');
    } catch (err) {
        showToast(err.message || '同步壁纸失败', 'error');
    }
}

async function handleClearWallpaper(displayId) {
    try {
        await window.electronAPI.clearWallpaper(displayId);
        delete appState.current[displayId];
        renderDisplays();
        showToast('已恢复该显示器为系统默认壁纸', 'info');
    } catch (err) {
        showToast(err.message || '清除壁纸失败', 'error');
    }
}

// --- URL Modal ---

function openUrlModal(displayId) {
    appState.urlTargetDisplayId = displayId;
    document.getElementById('url-input').value = '';
    document.getElementById('url-title-input').value = '';
    openDialogSafe(document.getElementById('url-modal'));
    document.getElementById('url-input').focus();
}

async function handleUrlSubmit(e) {
    e.preventDefault();
    if (!appState.urlTargetDisplayId) return;

    const url = document.getElementById('url-input').value.trim();
    const title = document.getElementById('url-title-input').value.trim();

    try {
        const applied = await window.electronAPI.setUrlWallpaper(appState.urlTargetDisplayId, url, {
            title: title || undefined
        });
        appState.current[appState.urlTargetDisplayId] = applied.entry;
        renderDisplays();
        closeDialogSafe(document.getElementById('url-modal'));
        showToast(`已设置网页壁纸：${applied.entry.title}`, 'success');
    } catch (err) {
        showToast(err.message || '网页壁纸设置失败', 'error');
    }
}

// --- History Modal ---

async function openHistoryModal(displayId) {
    appState.historyTargetDisplayId = displayId;
    appState.historyQuery = '';
    document.getElementById('history-search').value = '';

    const modal = document.getElementById('history-modal');
    const content = document.getElementById('history-content');
    content.innerHTML = '<div class="grid-empty">加载中...</div>';
    openDialogSafe(modal);

    try {
        appState.historyItems = await window.electronAPI.getHistory();
        renderHistoryGrid();
    } catch (err) {
        content.innerHTML = '';
        const errDiv = document.createElement('div');
        errDiv.className = 'grid-empty';
        errDiv.textContent = `加载失败：${err.message}`;
        content.appendChild(errDiv);
    }
}

function renderHistoryGrid() {
    const content = document.getElementById('history-content');
    const subtitle = document.getElementById('history-subtitle');
    content.innerHTML = '';

    const query = appState.historyQuery.trim().toLowerCase();
    const videoOnly = appState.historyTargetDisplayId === LOCKSCREEN_TARGET;
    const baseItems = videoOnly
        ? appState.historyItems.filter((item) => item.type === 'video')
        : appState.historyItems;
    const items = query
        ? baseItems.filter((item) =>
            (item.title || '').toLowerCase().includes(query) ||
            (item.path || '').toLowerCase().includes(query)
        )
        : baseItems;

    subtitle.textContent = videoOnly
        ? `动态锁屏仅支持视频 · 共 ${baseItems.length} 条视频记录${query ? ` · 匹配 ${items.length} 条` : ''}`
        : `共 ${appState.historyItems.length} 条记录${query ? ` · 匹配 ${items.length} 条` : ''}`;

    if (items.length === 0) {
        const empty = document.createElement('div');
        empty.className = 'grid-empty';
        empty.textContent = query
            ? '没有匹配的历史记录'
            : (videoOnly ? '暂无视频历史记录，可点击“选择本地视频”添加' : '暂无历史记录');
        content.appendChild(empty);
        return;
    }

    items.forEach((item) => {
        const card = document.createElement('div');
        card.className = 'history-item';
        card.title = item.path;

        const delBtn = document.createElement('button');
        delBtn.type = 'button';
        delBtn.className = 'history-delete-btn';
        delBtn.textContent = '×';
        delBtn.title = '删除记录';
        delBtn.onclick = async (e) => {
            e.stopPropagation();
            const ok = await showConfirm({
                title: '删除历史记录',
                message: `确定删除「${item.title}」吗？若该缓存文件未被其他屏幕使用，将一并释放磁盘空间。`,
                confirmText: '删除'
            });
            if (!ok) return;

            try {
                appState.historyItems = await window.electronAPI.deleteHistoryItem(item.path);
                renderHistoryGrid();
                showToast('已删除该条历史记录', 'info');
            } catch (err) {
                showToast(err.message || '删除失败', 'error');
            }
        };

        const thumb = document.createElement('div');
        thumb.className = 'history-thumb';

        const badge = document.createElement('span');
        badge.className = `preview-badge ${item.exists ? item.type : 'missing'}`;
        badge.textContent = item.exists ? typeLabel(item.type, item.path) : '已失效';
        thumb.appendChild(badge);

        if (!item.exists) {
            const missing = document.createElement('div');
            missing.className = 'preview-placeholder';
            missing.textContent = '文件已不存在';
            thumb.appendChild(missing);
        } else if (item.type === 'image') {
            const img = document.createElement('img');
            img.src = item.mediaUrl;
            img.loading = 'lazy';
            img.alt = item.title;
            thumb.appendChild(img);
        } else if (item.type === 'video') {
            const vid = document.createElement('video');
            vid.src = item.mediaUrl;
            vid.muted = true;
            vid.loop = true;
            vid.playsInline = true;
            vid.preload = 'metadata';
            card.addEventListener('mouseenter', () => {
                vid.play().catch(() => {});
            });
            card.addEventListener('mouseleave', () => {
                vid.pause();
            });
            thumb.appendChild(vid);
        } else {
            const htmlThumb = document.createElement('div');
            htmlThumb.className = 'history-html-thumb';
            htmlThumb.textContent = /^https?:\/\//i.test(item.path) ? 'WEB URL' : 'HTML';
            thumb.appendChild(htmlThumb);
        }

        const meta = document.createElement('div');
        meta.className = 'history-meta';

        const title = document.createElement('div');
        title.className = 'history-title';
        title.textContent = item.title;

        const time = document.createElement('div');
        time.className = 'history-time';
        time.textContent = formatTime(item.timestamp);

        meta.append(title, time);
        card.append(delBtn, thumb, meta);

        card.onclick = async () => {
            if (!appState.historyTargetDisplayId) return;
            if (!item.exists) {
                showToast('该历史记录对应的文件已丢失，无法应用', 'error');
                return;
            }
            try {
                if (appState.historyTargetDisplayId === LOCKSCREEN_TARGET) {
                    appState.lockScreen = await window.electronAPI.setLockScreenWallpaper(item.path, {
                        type: item.type,
                        title: item.title,
                        sourceUrl: item.sourceUrl
                    });
                    renderLockScreenSection();
                    closeDialogSafe(document.getElementById('history-modal'));
                    showToast(`已设为动态锁屏壁纸：${item.title}`, 'success');
                    return;
                }

                const applied = await window.electronAPI.setWallpaper(appState.historyTargetDisplayId, item.path, {
                    type: item.type,
                    fit: item.fit,
                    volume: item.volume,
                    playbackRate: item.playbackRate,
                    title: item.title,
                    sourceUrl: item.sourceUrl
                });
                appState.current[appState.historyTargetDisplayId] = applied.entry;
                renderDisplays();
                closeDialogSafe(document.getElementById('history-modal'));
                showToast(`已切换壁纸：${applied.entry.title}`, 'success');
            } catch (err) {
                showToast(err.message || '切换壁纸失败', 'error');
            }
        };

        content.appendChild(card);
    });
}

async function handleClearHistory() {
    if (appState.historyItems.length === 0) return;
    const ok = await showConfirm({
        title: '清空历史记录',
        message: '确定清空所有历史记录并清理未使用的闲置缓存文件吗？当前桌面正在使用的壁纸不受影响。',
        confirmText: '确认清空'
    });
    if (!ok) return;

    try {
        await window.electronAPI.clearHistory();
        appState.historyItems = [];
        renderHistoryGrid();
        showToast('已清空历史记录并释放闲置缓存', 'success');
    } catch (err) {
        showToast(err.message || '清空历史失败', 'error');
    }
}

// --- Online Gallery Modal (Search + Filter + Incremental Pagination) ---

async function openOnlineModal(displayId) {
    const videoOnly = displayId === LOCKSCREEN_TARGET;
    appState.onlineTargetDisplayId = displayId;
    appState.onlineCategory = '全部';
    appState.onlineTypeFilter = videoOnly ? 'video' : 'all';
    appState.onlineQuery = '';

    document.getElementById('online-search').value = '';
    document.querySelectorAll('#online-type-filter .seg-btn').forEach((btn) => {
        btn.disabled = videoOnly && btn.dataset.type !== 'video';
        btn.classList.toggle('active', btn.dataset.type === appState.onlineTypeFilter);
    });

    const modal = document.getElementById('online-modal');
    const grid = document.getElementById('online-content');
    grid.innerHTML = '<div class="grid-empty">正在加载图库...</div>';
    openDialogSafe(modal);

    try {
        appState.onlineItems = await window.electronAPI.getOnlineWallpapers();
        renderOnlineTabs();
        applyOnlineFilters();
    } catch (err) {
        grid.innerHTML = '';
        const errEl = document.createElement('div');
        errEl.className = 'grid-empty';
        errEl.textContent = `图库加载失败：${err.message}`;
        grid.appendChild(errEl);
    }
}

function renderOnlineTabs() {
    const container = document.getElementById('online-tabs');
    container.innerHTML = '';

    const counts = new Map();
    appState.onlineItems.forEach((item) => {
        counts.set(item.category, (counts.get(item.category) || 0) + 1);
    });

    const categories = ['全部', ...Array.from(counts.keys())];
    categories.forEach((cat) => {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = `tab-btn${cat === appState.onlineCategory ? ' active' : ''}`;
        const count = cat === '全部' ? appState.onlineItems.length : counts.get(cat);
        btn.textContent = `${cat} (${count})`;
        btn.onclick = () => {
            appState.onlineCategory = cat;
            renderOnlineTabs();
            applyOnlineFilters();
        };
        container.appendChild(btn);
    });
}

function applyOnlineFilters() {
    const query = appState.onlineQuery.trim().toLowerCase();

    appState.onlineFiltered = appState.onlineItems.filter((item) => {
        if (appState.onlineCategory !== '全部' && item.category !== appState.onlineCategory) {
            return false;
        }
        if (appState.onlineTypeFilter !== 'all' && item.type !== appState.onlineTypeFilter) {
            return false;
        }
        if (query) {
            const hay = `${item.title} ${item.category}`.toLowerCase();
            if (!hay.includes(query)) return false;
        }
        return true;
    });

    const grid = document.getElementById('online-content');
    const scrollBox = document.getElementById('online-scroll');
    grid.innerHTML = '';
    scrollBox.scrollTop = 0;
    appState.onlineRenderedCount = 0;

    if (appState.onlineFiltered.length === 0) {
        const empty = document.createElement('div');
        empty.className = 'grid-empty';
        empty.textContent = '当前筛选条件下没有壁纸';
        grid.appendChild(empty);
        updateOnlineSentinel();
        return;
    }

    appendOnlineBatch();
    setupOnlineObserver();
}

function createOnlineCard(item) {
    const card = document.createElement('div');
    card.className = 'online-item thumb-loading';

    const img = document.createElement('img');
    img.src = item.thumbnail || item.url;
    img.loading = 'lazy';
    img.decoding = 'async';
    img.alt = item.title;
    img.onload = () => {
        card.classList.remove('thumb-loading', 'thumb-error');
    };
    img.onerror = () => {
        if (img.src !== item.url && item.type === 'image') {
            img.src = item.url;
            return;
        }
        card.classList.remove('thumb-loading');
        card.classList.add('thumb-error');
    };

    const fallback = document.createElement('div');
    fallback.className = 'online-thumb-fallback';
    fallback.textContent = item.type === 'video' ? '动态视频预览不可用（仍可下载）' : '缩略图加载失败';

    const badges = document.createElement('div');
    badges.className = 'online-badges';
    if (item.type === 'video') {
        const vBadge = document.createElement('span');
        vBadge.className = 'badge-video';
        vBadge.textContent = '动态视频';
        badges.appendChild(vBadge);
    }
    if (item.cached) {
        const cBadge = document.createElement('span');
        cBadge.className = 'badge-cached';
        cBadge.textContent = '已缓存';
        badges.appendChild(cBadge);
    }

    const info = document.createElement('div');
    info.className = 'online-info';
    info.textContent = item.title;
    info.title = item.title;

    const overlay = document.createElement('div');
    overlay.className = 'loading-overlay';

    const progressText = document.createElement('div');
    progressText.className = 'progress-text';
    progressText.textContent = '准备下载...';

    const progressBar = document.createElement('div');
    progressBar.className = 'progress-bar';
    const progressFill = document.createElement('div');
    progressFill.className = 'progress-fill';
    progressBar.appendChild(progressFill);

    const cancelBtn = document.createElement('button');
    cancelBtn.type = 'button';
    cancelBtn.className = 'cancel-dl-btn';
    cancelBtn.textContent = '取消';

    overlay.append(progressText, progressBar, cancelBtn);
    card.append(img, fallback, badges, info, overlay);

    card.onclick = () => handleOnlineDownload(item, { card, progressText, progressFill, cancelBtn, badges });
    return card;
}

function appendOnlineBatch() {
    const grid = document.getElementById('online-content');
    const start = appState.onlineRenderedCount;
    const end = Math.min(start + PAGE_SIZE, appState.onlineFiltered.length);
    if (start >= end) {
        updateOnlineSentinel();
        return;
    }

    const frag = document.createDocumentFragment();
    for (let i = start; i < end; i++) {
        frag.appendChild(createOnlineCard(appState.onlineFiltered[i]));
    }
    grid.appendChild(frag);
    appState.onlineRenderedCount = end;
    updateOnlineSentinel();
}

function updateOnlineSentinel() {
    const sentinel = document.getElementById('online-sentinel');
    const subtitle = document.getElementById('online-subtitle');
    const total = appState.onlineFiltered.length;
    const shown = appState.onlineRenderedCount;

    subtitle.textContent = `当前筛选共 ${total} 张 · 已渲染 ${shown} 张`;

    if (total === 0) {
        sentinel.textContent = '';
    } else if (shown < total) {
        sentinel.textContent = `向下滚动加载更多（剩余 ${total - shown} 张）...`;
    } else {
        sentinel.textContent = `已全部加载（共 ${total} 张）`;
    }
}

function setupOnlineObserver() {
    if (appState.onlineObserver) {
        appState.onlineObserver.disconnect();
    }
    const scrollRoot = document.getElementById('online-scroll');
    const sentinel = document.getElementById('online-sentinel');

    appState.onlineObserver = new IntersectionObserver(
        (entries) => {
            if (entries.some((e) => e.isIntersecting) && appState.onlineRenderedCount < appState.onlineFiltered.length) {
                appendOnlineBatch();
            }
        },
        { root: scrollRoot, rootMargin: '260px' }
    );
    appState.onlineObserver.observe(sentinel);
}

async function handleOnlineDownload(item, ui) {
    if (ui.card.classList.contains('loading')) return;
    if (!appState.onlineTargetDisplayId) return;

    const downloadId = `dl_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
    ui.card.classList.add('loading');
    ui.progressFill.style.width = '0%';
    ui.progressText.textContent = item.cached ? '读取缓存...' : '连接中...';

    appState.activeDownloads.set(downloadId, ui);

    ui.cancelBtn.onclick = (e) => {
        e.stopPropagation();
        window.electronAPI.cancelDownload(downloadId);
    };

    try {
        const result = await window.electronAPI.downloadWallpaper(item.url, downloadId);

        if (appState.onlineTargetDisplayId === LOCKSCREEN_TARGET) {
            appState.lockScreen = await window.electronAPI.setLockScreenWallpaper(result.filePath, {
                type: item.type || 'image',
                title: item.title,
                sourceUrl: item.url
            });
            item.cached = true;
            if (!ui.badges.querySelector('.badge-cached')) {
                const cBadge = document.createElement('span');
                cBadge.className = 'badge-cached';
                cBadge.textContent = '已缓存';
                ui.badges.appendChild(cBadge);
            }
            renderLockScreenSection();
            closeDialogSafe(document.getElementById('online-modal'));
            showToast(
                result.cached ? `命中本地缓存，已设为动态锁屏：${item.title}` : `下载完成并设为动态锁屏：${item.title}`,
                'success'
            );
            return;
        }

        const applied = await window.electronAPI.setWallpaper(appState.onlineTargetDisplayId, result.filePath, {
            type: item.type || 'image',
            title: item.title,
            sourceUrl: item.url
        });

        // Mark cached in-memory so subsequent opens show badge immediately
        item.cached = true;
        if (!ui.badges.querySelector('.badge-cached')) {
            const cBadge = document.createElement('span');
            cBadge.className = 'badge-cached';
            cBadge.textContent = '已缓存';
            ui.badges.appendChild(cBadge);
        }

        appState.current[appState.onlineTargetDisplayId] = applied.entry;
        renderDisplays();
        closeDialogSafe(document.getElementById('online-modal'));
        showToast(
            result.cached ? `命中本地缓存，已应用：${item.title}` : `下载完成并应用：${item.title}`,
            'success'
        );
    } catch (err) {
        const msg = err && err.message ? err.message : '下载失败';
        if (msg.includes('取消')) {
            showToast('已取消下载', 'info');
        } else {
            showToast(`下载失败：${msg}`, 'error', 4200);
        }
    } finally {
        appState.activeDownloads.delete(downloadId);
        ui.card.classList.remove('loading');
        ui.cancelBtn.onclick = null;
    }
}

// --- Dynamic Lock Screen Section ---

async function handleLockScreenUpdate(patch, successMsg) {
    if (appState.lockScreenBusy) return;
    appState.lockScreenBusy = true;
    renderLockScreenSection();

    try {
        appState.lockScreen = await window.electronAPI.updateLockScreen(patch);
        if (successMsg) {
            showToast(successMsg, 'success');
        }
    } catch (err) {
        showToast(err.message || '更新动态锁屏配置失败', 'error', 4200);
    } finally {
        appState.lockScreenBusy = false;
        renderLockScreenSection();
    }
}

async function handleSelectLockScreenVideo() {
    try {
        const filePath = await window.electronAPI.selectMedia('video');
        if (!filePath) return;

        appState.lockScreenBusy = true;
        renderLockScreenSection();
        appState.lockScreen = await window.electronAPI.setLockScreenWallpaper(filePath, { type: 'video' });
        showToast('已更新动态锁屏视频', 'success');
    } catch (err) {
        showToast(err.message || '设置锁屏视频失败', 'error', 4200);
    } finally {
        appState.lockScreenBusy = false;
        renderLockScreenSection();
    }
}

function attachLockScreenDrop(card) {
    let dragDepth = 0;

    card.addEventListener('dragenter', (e) => {
        e.preventDefault();
        dragDepth += 1;
        card.classList.add('drag-over');
    });

    card.addEventListener('dragover', (e) => {
        e.preventDefault();
        if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy';
    });

    card.addEventListener('dragleave', () => {
        dragDepth = Math.max(0, dragDepth - 1);
        if (dragDepth === 0) card.classList.remove('drag-over');
    });

    card.addEventListener('drop', async (e) => {
        e.preventDefault();
        dragDepth = 0;
        card.classList.remove('drag-over');

        const files = e.dataTransfer && e.dataTransfer.files;
        if (!files || files.length === 0) return;

        const filePath = window.electronAPI.getPathForFile(files[0]);
        if (!filePath) {
            showToast('无法识别拖入文件的本地路径', 'error');
            return;
        }

        try {
            const resolved = await window.electronAPI.resolveDroppedFile(filePath);
            if (resolved.type !== 'video') {
                showToast('动态锁屏仅支持视频文件（MP4 / MOV / WebM / MKV）', 'error');
                return;
            }
            appState.lockScreenBusy = true;
            renderLockScreenSection();
            appState.lockScreen = await window.electronAPI.setLockScreenWallpaper(resolved.filePath, {
                type: 'video'
            });
            showToast('已将拖入视频设为独立动态锁屏', 'success');
        } catch (err) {
            showToast(err.message || '应用锁屏视频失败', 'error', 4200);
        } finally {
            appState.lockScreenBusy = false;
            renderLockScreenSection();
        }
    });
}

function renderLockScreenSection() {
    const container = document.getElementById('lockscreen-section');
    const metaEl = document.getElementById('lockscreen-status-meta');
    if (!container) return;

    container.innerHTML = '';
    const lsState = appState.lockScreen;
    if (!lsState) return;

    const { config, effectiveEntry, status } = lsState;
    const busy = appState.lockScreenBusy;

    if (!status || !status.supported) {
        metaEl.textContent = '需 macOS 26+ 原生用户态 Aerials 目录';
        const empty = document.createElement('div');
        empty.className = 'empty-state';
        empty.textContent = '当前系统未检测到可写的 macOS 原生动态锁屏通道（~/Library/Application Support/com.apple.wallpaper/aerials）。';
        container.appendChild(empty);
        return;
    }

    metaEl.textContent = config.enabled && status.aerialSlotAssetId
        ? '原生 Aerial 通道已激活（支持系统 ⌃⌘Q 动态锁屏）'
        : '支持 macOS 原生动态锁屏（免管理员密码）';

    const card = document.createElement('article');
    card.className = `lockscreen-card${config.enabled ? ' enabled' : ''}`;

    const dropHint = document.createElement('div');
    dropHint.className = 'drop-hint';
    dropHint.textContent = '释放视频文件以设为独立动态锁屏';
    card.appendChild(dropHint);

    // Top row: preview + info + enable switch & preview button
    const topRow = document.createElement('div');
    topRow.className = 'display-top';

    const leftSec = document.createElement('div');
    leftSec.className = 'display-left';

    const previewBox = document.createElement('div');
    previewBox.className = 'preview-box';
    previewBox.id = 'preview-lockscreen';
    const previewEntry = effectiveEntry
        ? { ...effectiveEntry, fit: 'cover', playbackRate: config.playbackRate }
        : null;
    renderPreviewContent(previewBox, previewEntry);

    const info = document.createElement('div');
    info.className = 'display-info';

    const titleRow = document.createElement('div');
    titleRow.className = 'display-title-row';

    const titleEl = document.createElement('span');
    titleEl.className = 'display-name';
    titleEl.textContent = 'macOS 原生动态视频锁屏';

    const stateTag = document.createElement('span');
    stateTag.className = `tag ${config.enabled ? 'tag-enabled' : 'tag-disabled'}`;
    stateTag.textContent = busy ? '编码同步中...' : (config.enabled ? '已启用 · ⌃⌘Q' : '未启用');

    titleRow.append(titleEl, stateTag);

    const modeDesc = document.createElement('div');
    modeDesc.className = 'display-meta';
    modeDesc.textContent = config.mode === 'custom'
        ? '来源模式：独立指定锁屏视频（与桌面壁纸分开管理）'
        : '来源模式：自动跟随主屏视频壁纸';

    const fileEl = document.createElement('div');
    fileEl.className = `current-file${effectiveEntry ? ' active' : ''}`;
    if (effectiveEntry) {
        fileEl.textContent = `当前锁屏视频：${effectiveEntry.title}`;
        fileEl.title = effectiveEntry.path;
    } else {
        fileEl.textContent = '当前锁屏视频：尚未选择（动态锁屏仅支持视频，请为主屏设视频或点击下方选择视频）';
    }

    info.append(titleRow, modeDesc, fileEl);
    leftSec.append(previewBox, info);

    const rightControls = document.createElement('div');
    rightControls.className = 'lockscreen-header-right';

    const switchLabel = document.createElement('label');
    switchLabel.className = 'switch-inline';
    const enableSwitch = document.createElement('input');
    enableSwitch.type = 'checkbox';
    enableSwitch.className = 'switch';
    enableSwitch.checked = Boolean(config.enabled);
    enableSwitch.disabled = busy;
    enableSwitch.onchange = () => {
        const nextEnabled = enableSwitch.checked;
        handleLockScreenUpdate(
            { enabled: nextEnabled },
            nextEnabled ? '已启用原生动态锁屏，可直接按 ⌃⌘Q 体验' : '已关闭动态锁屏并还原系统原配置'
        );
    };
    const switchText = document.createElement('span');
    switchText.textContent = '启用动态锁屏';
    switchLabel.append(switchText, enableSwitch);

    const previewBtn = document.createElement('button');
    previewBtn.type = 'button';
    previewBtn.className = 'btn primary';
    previewBtn.disabled = busy || !effectiveEntry;
    previewBtn.textContent = '预览锁屏视频';
    previewBtn.onclick = async () => {
        try {
            appState.lockScreenBusy = true;
            renderLockScreenSection();
            await window.electronAPI.previewLockScreen();
            showToast('已启动 macOS 原生动态锁屏预览', 'info');
        } catch (err) {
            showToast(err.message || '启动预览失败', 'error', 4200);
        } finally {
            appState.lockScreenBusy = false;
            renderLockScreenSection();
        }
    };

    rightControls.append(switchLabel, previewBtn);
    topRow.append(leftSec, rightControls);
    card.appendChild(topRow);

    // Source selector + video-only media buttons
    const sourceRow = document.createElement('div');
    sourceRow.className = 'lockscreen-source-row';

    const modeGroup = document.createElement('div');
    modeGroup.className = 'option-group';
    const modeLabel = document.createElement('span');
    modeLabel.textContent = '视频来源';
    const modeSeg = document.createElement('div');
    modeSeg.className = 'segmented';

    [
        { value: 'follow-primary', label: '跟随主屏视频' },
        { value: 'custom', label: '独立指定视频' }
    ].forEach((opt) => {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = `seg-btn${config.mode === opt.value ? ' active' : ''}`;
        btn.textContent = opt.label;
        btn.disabled = busy;
        btn.onclick = () => handleLockScreenUpdate({ mode: opt.value }, `已切换为「${opt.label}」`);
        modeSeg.appendChild(btn);
    });
    modeGroup.append(modeLabel, modeSeg);

    const mediaBtns = document.createElement('div');
    mediaBtns.className = 'display-actions';
    const mkBtn = (label, cls, handler) => {
        const b = document.createElement('button');
        b.type = 'button';
        b.className = `btn ${cls}`;
        b.textContent = label;
        b.disabled = busy;
        b.onclick = handler;
        return b;
    };
    mediaBtns.append(
        mkBtn('选择本地视频', 'btn-vid', handleSelectLockScreenVideo),
        mkBtn('历史视频', 'ghost', () => openHistoryModal(LOCKSCREEN_TARGET)),
        mkBtn('在线动态视频', 'btn-online', () => openOnlineModal(LOCKSCREEN_TARGET))
    );

    sourceRow.append(modeGroup, mediaBtns);
    card.appendChild(sourceRow);

    // Playback speed + actions row
    const optRow = document.createElement('div');
    optRow.className = 'display-options';

    const optLeft = document.createElement('div');
    optLeft.className = 'options-left';

    const rateGroup = document.createElement('div');
    rateGroup.className = 'option-group';
    const rateLabel = document.createElement('span');
    rateLabel.textContent = '锁屏播放倍速';
    const rateSel = document.createElement('select');
    rateSel.className = 'rate-select';
    rateSel.disabled = busy;
    [0.5, 0.75, 1, 1.25, 1.5, 2].forEach((r) => {
        const o = document.createElement('option');
        o.value = String(r);
        o.textContent = `${r}x`;
        if (Math.abs((config.playbackRate || 1) - r) < 0.01) o.selected = true;
        rateSel.appendChild(o);
    });
    rateSel.onchange = () => handleLockScreenUpdate({ playbackRate: Number(rateSel.value) }, `已更新锁屏播放倍速为 ${rateSel.value}x`);
    rateGroup.append(rateLabel, rateSel);

    optLeft.append(rateGroup);

    const optRight = document.createElement('div');
    optRight.className = 'options-right';

    if (config.enabled) {
        const resyncBtn = document.createElement('button');
        resyncBtn.type = 'button';
        resyncBtn.className = 'btn ghost';
        resyncBtn.disabled = busy;
        resyncBtn.textContent = '重新同步系统';
        resyncBtn.onclick = async () => {
            try {
                appState.lockScreenBusy = true;
                renderLockScreenSection();
                appState.lockScreen = await window.electronAPI.syncLockScreenNow();
                showToast('已重新同步原生动态锁屏视频', 'success');
            } catch (err) {
                showToast(err.message || '同步失败', 'error', 4200);
            } finally {
                appState.lockScreenBusy = false;
                renderLockScreenSection();
            }
        };
        optRight.appendChild(resyncBtn);
    }

    if (status.hasBackup) {
        const restoreBtn = document.createElement('button');
        restoreBtn.type = 'button';
        restoreBtn.className = 'btn danger-outline';
        restoreBtn.disabled = busy;
        restoreBtn.textContent = '还原系统原配置';
        restoreBtn.onclick = async () => {
            const ok = await showConfirm({
                title: '还原系统原锁屏配置',
                message: '将关闭动态锁屏、清理分配的槽位视频并恢复首次启用前的系统原始 Index.plist，确定继续吗？',
                confirmText: '确认还原'
            });
            if (!ok) return;
            try {
                appState.lockScreenBusy = true;
                renderLockScreenSection();
                const res = await window.electronAPI.restoreSystemLockScreen();
                appState.lockScreen = res.state;
                showToast(res.restored ? '已无损还原系统原锁屏配置' : '当前没有可还原的系统备份', 'success');
            } catch (err) {
                showToast(err.message || '还原失败', 'error');
            } finally {
                appState.lockScreenBusy = false;
                renderLockScreenSection();
            }
        };
        optRight.appendChild(restoreBtn);
    }

    optRow.append(optLeft, optRight);
    card.appendChild(optRow);

    // Concise status bar
    const tip = document.createElement('div');
    tip.className = `lockscreen-tip${config.enabled ? ' ready' : ''}`;
    const tipText = document.createElement('span');
    tipText.textContent = config.enabled
        ? '✓ 已生效：直接按系统 ⌃⌘Q 或点苹果菜单「锁定屏幕」即可动态播放视频；每次解锁后自动重置系统壁纸服务确保连续锁屏不黑屏。'
        : '开启后自动转码为 macOS 原生 Closed-GOP HEVC 视频并写入独立槽位，支持直接按 ⌃⌘Q 动态锁屏；关闭可随时一键还原。';
    tip.appendChild(tipText);
    card.appendChild(tip);

    attachLockScreenDrop(card);
    container.appendChild(card);
}

// --- Settings Modal ---

function renderSettingsModal() {
    document.getElementById('setting-pause-battery').checked = Boolean(appState.settings.pauseOnBattery);
    document.getElementById('setting-pause-lock').checked = Boolean(appState.settings.pauseOnScreenLock);
    document.getElementById('setting-launch-login').checked = Boolean(appState.settings.launchAtLogin);
    document.getElementById('setting-hide-dock').checked = Boolean(appState.settings.hideDockIcon);
    document.getElementById('setting-interactive-html').checked = Boolean(appState.settings.interactiveHtml);

    if (appState.cacheStats) {
        document.getElementById('cache-total-value').textContent =
            `${formatBytes(appState.cacheStats.totalBytes)} (${appState.cacheStats.totalFiles} 个文件)`;
        document.getElementById('cache-unused-value').textContent =
            `${formatBytes(appState.cacheStats.unusedBytes)} (${appState.cacheStats.unusedFiles} 个文件)`;
        document.getElementById('btn-cleanup-cache').disabled = appState.cacheStats.unusedFiles === 0;
    }
}

async function openSettingsModal() {
    openDialogSafe(document.getElementById('settings-modal'));
    renderSettingsModal();
    try {
        appState.cacheStats = await window.electronAPI.getCacheStats();
        renderSettingsModal();
    } catch (err) {
        console.error('Failed to load cache stats:', err);
    }
}

async function bindSettingToggle(id, settingKey) {
    const el = document.getElementById(id);
    el.addEventListener('change', async () => {
        try {
            appState.settings = await window.electronAPI.updateSettings({ [settingKey]: el.checked });
            showToast('设置已保存', 'success', 1800);
        } catch (err) {
            el.checked = !el.checked;
            showToast(err.message || '保存设置失败', 'error');
        }
    });
}

// --- Event Wiring & Bootstrap ---

function setupModalBackdropClose() {
    document.querySelectorAll('dialog.modal').forEach((dialog) => {
        dialog.addEventListener('click', (e) => {
            if (dialog.id === 'confirm-modal' || e.target !== dialog) return;
            const rect = dialog.getBoundingClientRect();
            const inside =
                e.clientX >= rect.left &&
                e.clientX <= rect.right &&
                e.clientY >= rect.top &&
                e.clientY <= rect.bottom;
            if (!inside) {
                closeDialogSafe(dialog);
            }
        });
    });

    document.querySelectorAll('[data-close-modal]').forEach((btn) => {
        btn.addEventListener('click', () => {
            const targetId = btn.getAttribute('data-close-modal');
            closeDialogSafe(document.getElementById(targetId));
        });
    });
}

function wireEvents() {
    setupModalBackdropClose();

    document.getElementById('btn-toggle-pause').onclick = async () => {
        appState.playback = await window.electronAPI.togglePause();
        syncTopbarControls();
    };

    document.getElementById('btn-toggle-mute').onclick = async () => {
        appState.playback = await window.electronAPI.toggleGlobalMute();
        syncTopbarControls();
    };

    document.getElementById('btn-refresh-displays').onclick = async () => {
        appState.displays = await window.electronAPI.refreshDisplays();
        appState.current = await window.electronAPI.getCurrentWallpapers();
        renderDisplays();
        showToast('显示器布局已刷新', 'info', 2000);
    };

    document.getElementById('btn-open-settings').onclick = openSettingsModal;
    document.getElementById('btn-clear-history').onclick = handleClearHistory;
    document.getElementById('url-form').onsubmit = handleUrlSubmit;

    // History search
    document.getElementById('history-search').addEventListener('input', (e) => {
        appState.historyQuery = e.target.value;
        renderHistoryGrid();
    });

    // Online gallery search (debounced)
    let searchTimer = null;
    document.getElementById('online-search').addEventListener('input', (e) => {
        clearTimeout(searchTimer);
        searchTimer = setTimeout(() => {
            appState.onlineQuery = e.target.value;
            applyOnlineFilters();
        }, 140);
    });

    // Online type segmented filter
    document.querySelectorAll('#online-type-filter .seg-btn').forEach((btn) => {
        btn.addEventListener('click', () => {
            appState.onlineTypeFilter = btn.dataset.type;
            document.querySelectorAll('#online-type-filter .seg-btn').forEach((b) => {
                b.classList.toggle('active', b === btn);
            });
            applyOnlineFilters();
        });
    });

    // Settings toggles
    bindSettingToggle('setting-pause-battery', 'pauseOnBattery');
    bindSettingToggle('setting-pause-lock', 'pauseOnScreenLock');
    bindSettingToggle('setting-launch-login', 'launchAtLogin');
    bindSettingToggle('setting-hide-dock', 'hideDockIcon');
    bindSettingToggle('setting-interactive-html', 'interactiveHtml');

    document.getElementById('btn-open-cache-dir').onclick = () => {
        window.electronAPI.openCacheFolder();
    };

    document.getElementById('btn-cleanup-cache').onclick = async () => {
        try {
            const res = await window.electronAPI.cleanupCache();
            appState.cacheStats = res.stats;
            renderSettingsModal();
            showToast(`已清理 ${res.removedCount} 个文件，释放 ${formatBytes(res.freedBytes)}`, 'success');
        } catch (err) {
            showToast(err.message || '清理缓存失败', 'error');
        }
    };

    // Main-process push listeners
    window.electronAPI.onDisplaysChanged((payload) => {
        if (!payload) return;
        appState.displays = payload.displays || [];
        appState.current = payload.current || {};
        renderDisplays();
    });

    window.electronAPI.onPlaybackStateChanged((playback) => {
        if (!playback) return;
        appState.playback = playback;
        syncTopbarControls();
    });

    window.electronAPI.onSettingsChanged((settings) => {
        if (!settings) return;
        appState.settings = settings;
        if (document.getElementById('settings-modal').open) {
            renderSettingsModal();
        }
    });

    window.electronAPI.onLockScreenChanged((lockScreenState) => {
        if (!lockScreenState) return;
        appState.lockScreen = lockScreenState;
        renderLockScreenSection();
    });

    window.addEventListener('focus', async () => {
        try {
            appState.lockScreen = await window.electronAPI.getLockScreenState();
            renderLockScreenSection();
        } catch {
            // ignore
        }
    });

    window.electronAPI.onDashboardVisibility((visible) => {
        appState.dashboardVisible = Boolean(visible);
        syncPreviewVideoPlayback();
    });

    window.electronAPI.onDownloadProgress((progress) => {
        if (!progress || !progress.downloadId) return;
        const ui = appState.activeDownloads.get(progress.downloadId);
        if (!ui) return;

        if (progress.percent !== null && progress.percent !== undefined) {
            ui.progressFill.style.width = `${progress.percent}%`;
            ui.progressText.textContent = `下载中 ${progress.percent}% (${formatBytes(progress.receivedBytes)})`;
        } else {
            ui.progressFill.style.width = '50%';
            ui.progressText.textContent = `已下载 ${formatBytes(progress.receivedBytes)}`;
        }
    });
}

async function bootstrap() {
    wireEvents();
    try {
        const state = await window.electronAPI.getInitialState();
        appState.displays = state.displays || [];
        appState.current = state.current || {};
        appState.playback = state.playback || appState.playback;
        appState.settings = state.settings || appState.settings;
        appState.cacheStats = state.cacheStats || null;
        appState.lockScreen = state.lockScreen || null;

        syncTopbarControls();
        renderDisplays();
        renderLockScreenSection();
    } catch (err) {
        console.error('Failed to bootstrap dashboard:', err);
        document.getElementById('display-list').innerHTML =
            '<div class="empty-state">初始化控制中心失败，请重启应用。</div>';
    }
}

bootstrap();
