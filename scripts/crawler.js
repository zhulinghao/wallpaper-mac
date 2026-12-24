const fs = require('fs');
const path = require('path');

const OUTPUT_FILE = path.join(__dirname, '../Sources/WallpaperMacCore/Resources/online-wallpapers.json');
const DEFAULT_MAX_PAGES = 3;
const REQUEST_TIMEOUT_MS = 12000;

const USER_AGENT =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

// GID mapping:
// 2: Genshin Impact
// 6: Honkai: Star Rail
// 8: Zenless Zone Zero
const SOURCES = [
    { name: 'Genshin Impact', category: 'Genshin Impact', gid: 2 },
    { name: 'Honkai: Star Rail', category: 'Honkai: Star Rail', gid: 6 },
    { name: 'Zenless Zone Zero', category: 'Zenless Zone Zero', gid: 8 }
];

function sleep(ms) {
    return new Promise((resolve) => setTimeout(resolve, ms));
}

function parseMaxPages() {
    const arg = process.argv.find((item) => item.startsWith('--pages='));
    if (!arg) return DEFAULT_MAX_PAGES;
    const parsed = Number(arg.split('=')[1]);
    return Number.isInteger(parsed) && parsed > 0 && parsed <= 20 ? parsed : DEFAULT_MAX_PAGES;
}

async function fetchJsonWithTimeout(url, headers = {}) {
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
    try {
        const res = await fetch(url, {
            signal: controller.signal,
            headers: {
                'User-Agent': USER_AGENT,
                ...headers
            }
        });
        if (!res.ok) {
            throw new Error(`HTTP ${res.status} ${res.statusText}`);
        }
        return await res.json();
    } finally {
        clearTimeout(timeoutId);
    }
}

async function fetchMihoyoSearch(source, maxPages) {
    const items = [];
    const seenUrls = new Set();
    let lastId = '0';

    console.log(`[Crawler] Searching ${source.name} (up to ${maxPages} pages)...`);

    for (let page = 0; page < maxPages; page++) {
        const params = new URLSearchParams({
            keyword: '壁纸',
            gids: String(source.gid),
            size: '20',
            last_id: String(lastId)
        });
        const url = `https://bbs-api.mihoyo.com/post/wapi/searchPosts?${params.toString()}`;

        try {
            const json = await fetchJsonWithTimeout(url, {
                Referer: 'https://www.miyoushe.com/'
            });

            if (json.retcode !== 0) {
                console.error(`[Crawler] API error for ${source.name}: ${json.message}`);
                break;
            }

            const posts = json.data && Array.isArray(json.data.posts) ? json.data.posts : [];
            if (posts.length === 0) {
                break;
            }

            const nextLastId = json.data.last_id;
            for (const post of posts) {
                const actualPost = post.post || post;
                const subject = (actualPost.subject || source.name).trim();
                const images = Array.isArray(actualPost.images) ? actualPost.images : [];

                images.forEach((imgUrl, index) => {
                    if (typeof imgUrl !== 'string' || !/^https?:\/\//i.test(imgUrl)) return;
                    if (seenUrls.has(imgUrl)) return;
                    seenUrls.add(imgUrl);

                    items.push({
                        title: images.length > 1 ? `${subject} (${index + 1})` : subject,
                        type: 'image',
                        url: imgUrl,
                        category: source.category,
                        thumbnail: `${imgUrl}?x-oss-process=image/resize,m_fixed,h_300`
                    });
                });
            }

            console.log(`[Crawler] ${source.name} page ${page + 1}: +${posts.length} posts (${items.length} images total)`);

            if (json.data.is_last || !nextLastId || String(nextLastId) === String(lastId)) {
                break;
            }
            lastId = String(nextLastId);
            await sleep(500);
        } catch (err) {
            console.error(`[Crawler] Failed on ${source.name} page ${page + 1}:`, err.message);
            break;
        }
    }

    return items;
}

async function fetchKuroFallback() {
    return [
        {
            title: 'Wuthering Waves - Jinhsi',
            type: 'image',
            url: 'https://prod-all-slug-api.kurobbs.com/backend/cdn/image/2024/06/25/e4e082f0-32d7-4c07-88d4-539655f448c2.png',
            category: 'Wuthering Waves',
            thumbnail: 'https://prod-all-slug-api.kurobbs.com/backend/cdn/image/2024/06/25/e4e082f0-32d7-4c07-88d4-539655f448c2.png?x-oss-process=image/resize,h_300'
        },
        {
            title: 'Wuthering Waves - Changli',
            type: 'image',
            url: 'https://prod-all-slug-api.kurobbs.com/backend/cdn/image/2024/07/16/aaa6612b-3e5e-4458-9411-4643ba30284e.jpg',
            category: 'Wuthering Waves',
            thumbnail: 'https://prod-all-slug-api.kurobbs.com/backend/cdn/image/2024/07/16/aaa6612b-3e5e-4458-9411-4643ba30284e.jpg?x-oss-process=image/resize,h_300'
        }
    ];
}

function writeJsonAtomic(targetPath, data) {
    const tmpPath = `${targetPath}.tmp.${process.pid}.${Date.now()}`;
    fs.writeFileSync(tmpPath, JSON.stringify(data, null, 2), 'utf-8');
    fs.renameSync(tmpPath, targetPath);
}

async function main() {
    const maxPages = parseMaxPages();
    let fetched = [];

    for (const source of SOURCES) {
        const results = await fetchMihoyoSearch(source, maxPages);
        fetched = fetched.concat(results);
        await sleep(500);
    }

    const kuroResults = await fetchKuroFallback();
    fetched = fetched.concat(kuroResults);

    let existing = [];
    if (fs.existsSync(OUTPUT_FILE)) {
        try {
            const parsed = JSON.parse(fs.readFileSync(OUTPUT_FILE, 'utf-8'));
            if (Array.isArray(parsed)) existing = parsed;
        } catch {
            console.warn('[Crawler] Existing JSON corrupt, starting fresh.');
        }
    }

    // Prioritize existing videos, then freshly crawled items, then remaining custom/existing items
    const existingVideos = existing.filter((i) => i && i.type === 'video');
    const combined = [...existingVideos, ...fetched, ...existing];

    const unique = [];
    const seenUrls = new Set();
    for (const item of combined) {
        if (!item || typeof item.url !== 'string' || !/^https?:\/\//i.test(item.url)) continue;
        if (seenUrls.has(item.url)) continue;
        seenUrls.add(item.url);
        unique.push(item);
    }

    writeJsonAtomic(OUTPUT_FILE, unique);
    console.log(`[Crawler] Saved ${unique.length} unique wallpapers to ${OUTPUT_FILE}`);
}

main().catch((err) => {
    console.error('[Crawler] Unexpected failure:', err);
    process.exitCode = 1;
});
