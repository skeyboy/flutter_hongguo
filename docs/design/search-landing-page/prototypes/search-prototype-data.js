/* 搜索落地页原型 · 共享模拟数据（离线，不依赖外网）
 * 剧名沿用 ../redesign/README.md 白名单中的真值剧名；热度/榜名为示意，不代表线上真实值。
 * 版本：search-landing/1.0.0
 */
window.SEARCH_DEMO = (function () {
  const history = [
    '重回1990',
    '重生九零',
    '总裁夫人马甲掉了',
  ];

  const hotList = [
    { rank: 1, title: '重回1990', badge: '爆剧', group: '热搜', note: '热度上榜' },
    { rank: 2, title: '重生九零', badge: '新剧', group: '热搜', note: '最新上架' },
    { rank: 3, title: '总裁夫人马甲掉了', badge: '红果首发', group: '剧集', note: '热度上榜' },
    { rank: 4, title: '离婚后他才知道资方只认我', badge: '', group: '剧集', note: '热度上榜' },
    { rank: 5, title: '重生九零', badge: '新剧', group: '漫剧', note: '最新上架' },
    { rank: 6, title: '重回1990', badge: '', group: '演员', note: '热度上榜' },
  ];

  const guess = ['年代重生', '逆袭爽剧', '都市情感', '悬疑反转'];

  const suggestions = {
    '重': ['重回1990', '重生九零', '重启人生', '重逢之后'],
    '重生': ['重生九零', '重生之都市修仙', '重生天后', '重生逆袭'],
    '总裁': ['总裁夫人马甲掉了', '总裁的替身妻', '总裁别追了'],
    '离婚': ['离婚后他才知道资方只认我', '离婚当天我脱粉了', '离婚后我成了首富'],
  };

  const results = [
    { title: '重回1990', cover: '重', genre: '年代 · 重生', eps: '全 82 集', badge: '爆剧', hot: '热度上榜', intro: '一场意外让林晓重回 1990 年，这一次她要亲手改掉命运的剧本。' },
    { title: '重生九零', cover: '重', genre: '年代 · 逆袭', eps: '全 96 集', badge: '新剧', hot: '最新上架', intro: '从摆摊到建立商业帝国，她把上一辈子的遗憾一一补回。' },
    { title: '总裁夫人马甲掉了', cover: '总', genre: '都市 · 甜宠', eps: '更新至 61 集', badge: '红果首发', hot: '热度上榜', intro: '隐藏身份的她被全网嘲讽，直到马甲一层层掉落。' },
    { title: '离婚后他才知道资方只认我', cover: '离', genre: '都市 · 情感', eps: '全 74 集', badge: '', hot: '热度上榜', intro: '签完离婚协议，他才发现这部剧的投资人是她。' },
    { title: '重逢之后', cover: '重', genre: '都市 · 情感', eps: '全 68 集', badge: '', hot: '热度上榜', intro: '十年后再见，他们都已不是当年的模样。' },
    { title: '重启人生', cover: '启', genre: '悬疑 · 反转', eps: '全 55 集', badge: '新剧', hot: '最新上架', intro: '每一次醒来，都是同一天；直到他找到那个变量。' },
    { title: '重生之都市修仙', cover: '仙', genre: '玄幻 · 逆袭', eps: '全 120 集', badge: '', hot: '热度上榜', intro: '仙尊重生现代都市，从外卖员开始重走修行路。' },
    { title: '总裁的替身妻', cover: '总', genre: '都市 · 甜宠', eps: '全 89 集', badge: '', hot: '热度上榜', intro: '她以为自己只是替身，却不知他早已认出了她。' },
  ];

  const people = [
    { name: '演员 · 林某某', note: '主演 3 部' },
    { name: '演员 · 周某某', note: '主演 2 部' },
    { name: '导演 · 陈某某', note: '作品 5 部' },
  ];

  const voiceHints = [
    '我想看年代重生',
    '找一部甜宠短剧',
    '悬疑但不要太恐怖',
    '有搞笑的都市剧吗',
  ];

  return { history, hotList, guess, suggestions, results, people, voiceHints };
})();
