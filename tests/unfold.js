// 휴대폰에서 접혀 있는 카드(Fold)를 바로 펼쳐, 안쪽 기능 시험이 접기와 상관없이 돌게 함. 접기 자체는 e2e-tidy.js가 봄
module.exports = () => { const open = () => document.querySelectorAll('.foldh[aria-expanded="false"]').forEach((b) => { if (!b.dataset.seen) { b.dataset.seen = 1; b.click(); } }); new MutationObserver(open).observe(document, { childList: true, subtree: true }); };
