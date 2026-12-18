const stageEl = document.getElementById('stage');
const imgEl = document.getElementById('wallpaper-img');
const vidEl = document.getElementById('wallpaper-vid');
const frameEl = document.getElementById('wallpaper-frame');

const state = {
    type: null,
    source: '',
    fit: 'cover',
    volume: 0,
    playbackRate: 1,
    paused: false,
    globalMuted: true,
    renderToken: 0
};

function applyFitMode(fit) {
    const mode = fit === 'contain' || fit === 'fill' ? fit : 'cover';
    state.fit = mode;
    imgEl.style.objectFit = mode;
    vidEl.style.objectFit = mode;
    stageEl.classList.toggle('fit-contain', mode === 'contain' && Boolean(state.type));
}

function applyAudioAndPlayback(forceResume = false) {
    if (state.type !== 'video') return;

    const effectiveMuted = state.globalMuted || state.volume <= 0.001;
    vidEl.muted = effectiveMuted;
    vidEl.volume = Math.max(0, Math.min(1, state.volume));
    vidEl.playbackRate = Math.max(0.25, Math.min(2, state.playbackRate));

    if (state.paused) {
        if (!vidEl.paused) vidEl.pause();
        return;
    }

    if (!state.source) return;

    // Recover hardware decoder if macOS sleep/lock invalidated media state
    if (forceResume && (vidEl.error || vidEl.readyState < 2 || !vidEl.src)) {
        const prevTime = Number.isFinite(vidEl.currentTime) ? vidEl.currentTime : 0;
        vidEl.src = state.source;
        vidEl.load();
        vidEl.onloadeddata = () => {
            if (prevTime > 0 && Number.isFinite(vidEl.duration) && prevTime < vidEl.duration) {
                try {
                    vidEl.currentTime = prevTime;
                } catch {
                    // ignore seek error
                }
            }
            vidEl.classList.add('active');
            vidEl.play().catch((e) => console.error('Video resume play failed:', e));
        };
        return;
    }

    if (vidEl.src) {
        vidEl.play().catch((err) => {
            // Fallback to muted playback if autoplay policy rejects unmuted audio
            if (!vidEl.muted) {
                vidEl.muted = true;
                vidEl.play().catch((e) => console.error('Video autoplay failed:', e));
            } else {
                console.error('Video play failed:', err);
            }
        });
    }
}

function clearAllLayers() {
    state.renderToken += 1;
    state.type = null;
    state.source = '';

    stageEl.classList.remove('fit-contain');

    imgEl.classList.remove('active');
    vidEl.classList.remove('active');
    frameEl.classList.remove('active');

    vidEl.pause();
    vidEl.removeAttribute('src');
    vidEl.load();

    imgEl.removeAttribute('src');
    frameEl.src = 'about:blank';
}

function renderWallpaper(payload) {
    if (!payload || !payload.source) {
        clearAllLayers();
        return;
    }

    const token = ++state.renderToken;
    const {
        source,
        type,
        fit = 'cover',
        volume = 0,
        playbackRate = 1,
        paused = false,
        globalMuted = true
    } = payload;

    state.type = type;
    state.source = source;
    state.volume = volume;
    state.playbackRate = playbackRate;
    state.paused = Boolean(paused);
    state.globalMuted = Boolean(globalMuted);

    // Hide inactive layers
    imgEl.classList.remove('active');
    vidEl.classList.remove('active');
    frameEl.classList.remove('active');

    if (type !== 'video') {
        vidEl.pause();
        vidEl.removeAttribute('src');
        vidEl.load();
    }
    if (type !== 'image') {
        imgEl.removeAttribute('src');
    }
    if (type !== 'html') {
        frameEl.src = 'about:blank';
    }

    applyFitMode(fit);

    if (type === 'image') {
        imgEl.onload = () => {
            if (token !== state.renderToken) return;
            imgEl.classList.add('active');
        };
        imgEl.onerror = () => {
            if (token !== state.renderToken) return;
            console.error('Failed to load image wallpaper:', source);
            clearAllLayers();
        };
        imgEl.src = source;
        if (imgEl.complete && imgEl.naturalWidth > 0) {
            imgEl.classList.add('active');
        }
    } else if (type === 'video') {
        const revealVideo = () => {
            if (token !== state.renderToken) return;
            vidEl.classList.add('active');
            applyAudioAndPlayback();
        };

        vidEl.onloadeddata = revealVideo;
        vidEl.onerror = () => {
            if (token !== state.renderToken) return;
            console.error('Failed to load video wallpaper:', source);
            clearAllLayers();
        };

        vidEl.muted = state.globalMuted || state.volume <= 0.001;
        vidEl.volume = Math.max(0, Math.min(1, state.volume));
        vidEl.playbackRate = Math.max(0.25, Math.min(2, state.playbackRate));
        vidEl.src = source;
        vidEl.load();
    } else if (type === 'html') {
        frameEl.onload = () => {
            if (token !== state.renderToken) return;
            frameEl.classList.add('active');
        };
        frameEl.src = source;
    }
}

window.electronAPI.onWallpaperUpdate((payload) => {
    renderWallpaper(payload);
});

window.electronAPI.onWallpaperOptionsUpdate((patch) => {
    if (!patch) return;
    if (patch.fit) applyFitMode(patch.fit);
    if (patch.volume !== undefined) state.volume = patch.volume;
    if (patch.playbackRate !== undefined) state.playbackRate = patch.playbackRate;
    applyAudioAndPlayback();
});

window.electronAPI.onPlaybackStateChanged((playback) => {
    if (!playback) return;
    state.paused = Boolean(playback.effectivelyPaused);
    state.globalMuted = Boolean(playback.globalMuted);
    applyAudioAndPlayback(Boolean(playback.forceResume));
});

window.electronAPI.onWallpaperClear(() => {
    clearAllLayers();
});
