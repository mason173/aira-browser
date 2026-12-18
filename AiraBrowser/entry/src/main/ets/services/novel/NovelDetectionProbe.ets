import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from '../web/WebDocumentInjectionPolicy';

export type NovelDetectionSignal = 'candidate' | 'none' | 'restricted';
export const NOVEL_DETECTION_RESTRICTED: string = 'restricted';

// Sample both ends: navigation often follows hundreds of paragraphs. Avoid
// materializing full link collections, subtree text or layout information.
const NOVEL_PAGE_SIGNALS: string = `(function(){
  var chapters = 0, images = 0, pager = false, title = false;
  function label(el){
    var value = '';
    for (var c = el.firstChild, i = 0; c && i < 4; c = c.nextSibling, i++){
      var text = c.nodeType === 3 ? c : c.firstChild;
      if (text && text.nodeType === 3) value += text.substringData(0, 64);
    }
    return value.replace(/[\\s—–－_·•-]/g, '');
  }
  function inspect(el){
    var tag = el.tagName;
    if (tag === 'META') return el.getAttribute('property') === 'og:novel:book_name';
    if (tag === 'SCRIPT' && el.type === 'application/ld+json'){
      var data = el.firstChild;
      return data && data.nodeType === 3 &&
        /@type[\\s\\S]{0,96}\\b(?:Book|Novel|ComicSeries)\\b/i.test(data.substringData(0, 2048));
    }
    if (tag === 'IMG') images++;
    if (tag === 'A' && el.hasAttribute('href')){
      var link = label(el);
      if (/[上下]一[章话話]|章节目录|完整目录|全部章节|返回目录/.test(link)) return true;
      if (/^[上下]一?页$/.test(link)) pager = true;
      if (link === '目录') title = true;
      if (/第?[0-9零〇一二两三四五六七八九十百千万]+[章话話回節节、，]|序章|楔子|番外/.test(link) &&
        ++chapters >= 3) return true;
    }
    if (tag === 'H1' || tag === 'TITLE'){
      if (/章|话|話|楔子|番外|开篇/.test(label(el))) title = true;
    }
    return pager && (title || images >= 3);
  }
  var it = document.createTreeWalker(document.documentElement, 1);
  for (var i = 0; i < 160; i++){
    if (!it.nextNode()) return 'none';
    if (inspect(it.currentNode)) return 'candidate';
  }
  var stop = it.currentNode;
  it.currentNode = document.documentElement;
  for (var depth = 0; depth < 24 && it.lastChild(); depth++){}
  for (var j = 0; j < 80 && it.currentNode !== stop; j++){
    if (inspect(it.currentNode)) return 'candidate';
    if (!it.previousNode()) break;
  }
  return 'none';
})()`;

export function buildNovelDetectionProbe(knownSite: boolean): string {
  const signal: string = knownSite ? "'candidate'" : NOVEL_PAGE_SIGNALS;
  return `(${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) ? '${NOVEL_DETECTION_RESTRICTED}' : ${signal};`;
}
