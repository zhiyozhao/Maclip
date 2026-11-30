// No analytics, network calls, clipboard access or persistent preferences.
const parameters = new URLSearchParams(location.search);
function setLanguage(language) {
  const lang = language === 'en' ? 'en' : 'zh';
  document.documentElement.dataset.lang = lang;
  document.documentElement.lang = lang === 'en' ? 'en' : 'zh-Hans';
  document.title = lang === 'en' ? 'Maclip — Find what you copied' : 'Maclip — 用拼音找回复制过的东西';
  document.querySelectorAll('[data-language]').forEach(button => {
    button.setAttribute('aria-pressed', String(button.dataset.language === lang));
  });
  document.querySelector('#demo').setAttribute('aria-label', lang === 'en'
    ? 'Illustrated Maclip interface: shdz finds 收货地址'
    : 'Maclip 合成界面演示：shdz 搜索收货地址');
}
setLanguage(parameters.get('lang') || (navigator.language.startsWith('zh') ? 'zh' : 'en'));
document.querySelectorAll('[data-language]').forEach(button => {
  button.addEventListener('click', () => {
    setLanguage(button.dataset.language);
    const url = new URL(location.href);
    url.searchParams.set('lang', button.dataset.language);
    history.replaceState(null, '', url);
  });
});
