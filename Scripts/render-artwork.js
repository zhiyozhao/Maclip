async page => {
  for (const lang of ['zh', 'en']) {
    await page.goto('http://127.0.0.1:4173/?lang=' + lang);
    await page.evaluate(() => document.fonts.ready);
    await page.locator('#demo').screenshot({path:'site/assets/demo-' + lang + '.png',scale:'device'});
  }
  return {scale:await page.evaluate(() => devicePixelRatio),source:'synthetic HTML/CSS only'};
}
