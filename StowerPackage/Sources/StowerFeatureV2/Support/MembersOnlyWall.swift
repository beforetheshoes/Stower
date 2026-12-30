import SwiftSoup

/// The block a site shows in place of an article, or after the start of it,
/// to people who are not members.
enum MembersOnlyWall {
    /// Shown with an article that was saved as far as the site shows it.
    static let partialArticleWarning =
        "This article is for members only. Stower saved the part the site shows without signing in."

    /// What a rendered page says of the rest of its article.
    enum Finding: String {
        case nothing = ""
        /// The block is there.
        case wall = "wall"
        /// The rest is hidden in a box named for the purpose. Some sites send
        /// every article like that, and take the box away or put the block up
        /// once they know who is reading.
        case undecided = "undecided"
    }

    /// Looks for the block in the rendered page, and returns a `Finding`. The
    /// block is marked as hidden, so that it is not taken for a
    /// part of the article.
    ///
    /// Words alone are not enough, as an article may quote them: the block
    /// also has to offer a way to sign in or subscribe. That the site
    /// describes the article as not free is no sign by itself either, since
    /// it does so for its members too. It lets fainter wording count, as does
    /// an article whose remaining paragraphs are in the page but hidden.
    ///
    /// What such a site hides is not for the reader. It is marked along with
    /// the block, pictures and captions included. Hidden slides beside the
    /// part that is shown are not marked.
    static let findJavaScript = #"""
        (() => {
          if (!document.body) return '';
          const plain = (el) => (el.textContent || '').replace(/\s+/g, ' ').trim();
          const isClosed = new RegExp([
            '\\b(this|the) (post|article|story|content|page|newsletter) is (only |exclusively |available |reserved )*(for|to) ([\\w-]+ ){0,3}(members|subscribers)\\b',
            '\\b(sign up|subscribe|sign in|log in|join|upgrade|become an? [\\w -]{0,30}(member|subscriber)) (now |today )?(for (free )?access to this (post|article|story)|to (continue|keep) reading|to (read|unlock|access|view) (this|the (rest|full|whole)))\\b',
            '\\b(to (continue|keep) reading|to (read|unlock) (this|the (rest|full|whole)) [\\w ]{0,20}),? (please )?(sign in|log in|subscribe|sign up|register|become a)\\b',
          ].join('|'), 'i');
          const offersMembership = /\balready (have an account|a (subscriber|member))\b|\bstart (your |a )?([\w-]+ )?free trial\b|\bunlock (all|every|unlimited|more) ([\w-]+ ){0,3}(articles?|stories|content|access) (by subscribing|with a subscription|when you subscribe)\b/i;
          const signIn = /sign[ -]?(in|up)|log[ -]?in|subscri|register|member|free trial|\bjoin\b/i;
          const isDeclared = [...document.querySelectorAll('script[type="application/ld+json"]')]
            .some((script) => /"isAccessibleForFree"\s*:\s*"?(https?:\/\/schema\.org\/)?false/i.test(script.textContent));

          const isShown = (el) => el.checkVisibility
            ? el.checkVisibility({ visibilityProperty: true, opacityProperty: true })
            : el.getClientRects().length > 0;
          const isHidden = (el) => {
            const style = getComputedStyle(el);
            return style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse';
          };
          const outermostHidden = (el) => {
            let hidden = null;
            for (let at = el; at && at !== document.body; at = at.parentElement) {
              if (isHidden(at)) hidden = at;
            }
            return hidden;
          };
          // A gallery shows one slide and hides the ones next to it.
          const media = 'img, picture, video';
          const isSlide = (el) => {
            const hidden = outermostHidden(el);
            return !!hidden && !!hidden.querySelector(media) && [...hidden.parentElement.children].some((other) =>
              other !== hidden && other.localName === hidden.localName && !isHidden(other)
                && (other.matches(media) || other.querySelector(media)));
          };
          const isBefore = (a, b) => !!(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);
          const paragraphs = [...document.querySelectorAll('p')]
            .filter((p) => p.closest('main, article, [role=main]') && !p.closest('nav, footer, aside') && plain(p).length >= 80);
          const shown = paragraphs.filter(isShown);
          const unseen = paragraphs.filter((p) =>
            outermostHidden(p) && !isSlide(p) && !p.closest('[data-stower-folded=section]'));
          const hiddenAfter = (last) => unseen.filter((p) => !last || isBefore(last, p));
          const isCutShort = hiddenAfter(shown.at(-1)).length >= 3;
          const isWall = (text) => isClosed.test(text) || ((isDeclared || isCutShort) && offersMembership.test(text));

          const roots = [document.body];
          for (const root of roots) {
            for (const el of root.querySelectorAll('*')) {
              if (el.shadowRoot) roots.push(el.shadowRoot);
            }
          }
          const hasOther = (parent, el, kinds) => [...parent.querySelectorAll(kinds)]
            .some((other) => !el.contains(other) && !other.contains(el));
          // Plans and prices come in many short lines, an article does not.
          const addsOnlyPrices = (parent, el) => {
            if (hasOther(parent, el, 'h1, li, table, pre, blockquote')) return false;
            const lines = [];
            const walker = document.createTreeWalker(parent, NodeFilter.SHOW_TEXT);
            while (walker.nextNode()) {
              const node = walker.currentNode;
              if (!el.contains(node) && !node.parentElement.closest('script, style')) lines.push(plain(node));
            }
            const added = lines.join(' ');
            return added.length <= 1500 && lines.every((line) => line.length <= 100)
              && /[$€£¥]\s?\d|\bper (week|month|year)\b/i.test(added);
          };

          const walls = [];
          for (const root of roots) {
            for (const el of root.querySelectorAll('h1,h2,h3,h4,h5,h6,p,div,span,section,strong,b,a,button,label,li')) {
              const text = plain(el);
              if (text.length > 250 || !isWall(text) || !isShown(el)) continue;
              if ([...el.children].some((child) => isWall(plain(child)))) continue;
              if (el.closest('nav, footer, [role=navigation], [data-stower-hidden]')) continue;
              if (el.closest('header, [role=banner]') && !el.closest('main, article, [role=main]')) continue;
              // The rest of the block, as long as it is only more of the same.
              let block = el;
              while (block.parentElement && !block.parentElement.matches('body, main, article, [role=main]')) {
                const parent = block.parentElement;
                if (hasOther(parent, block, 'p, figure, img, picture, video')) break;
                if (plain(parent).length - plain(block).length > 250 && !addsOnlyPrices(parent, block)) break;
                block = parent;
              }
              const offers = [block, ...block.querySelectorAll('a, button')].some((link) =>
                link.matches('a, button') && signIn.test(plain(link) + ' ' + (link.getAttribute('href') || '')));
              if (!offers) continue;
              block.setAttribute('data-stower-hidden', '1');
              walls.push(root.host ?? block);
            }
          }
          const finding = walls.length ? 'wall' : 'undecided';
          if (!walls.length && isCutShort) {
            const box = hiddenAfter(shown.at(-1)).map((p) => p.closest('[class*=paywall i], [id*=paywall i]')).find((el) => el && isHidden(el));
            if (box) walls.push(box);
          }
          if (!walls.length) return '';

          // The article ends at the block, if that stands below the text, or
          // at the first paragraph hidden after the last one shown.
          const text = shown.filter((p) => !walls.some((wall) => wall.contains(p)));
          const lengthOf = (list) => list.reduce((sum, p) => sum + plain(p).length, 0);
          const ends = walls.filter((wall) =>
            lengthOf(text.filter((p) => isBefore(wall, p))) <= lengthOf(text.filter((p) => isBefore(p, wall))));
          const end = [...ends, ...hiddenAfter(text.at(-1)).slice(0, 1)].reduce((first, el) => (first && isBefore(first, el) ? first : el), null);
          if (!end) return finding;
          for (const el of document.body.querySelectorAll('*')) {
            if (el.matches('script, style, noscript, template') || el.closest('[data-stower-hidden]')) continue;
            if (!isHidden(el) || !(el === end || el.contains(end) || isBefore(end, el))) continue;
            el.setAttribute('data-stower-hidden', '1');
          }
          return finding;
        })()
        """#

    /// Takes away the marks on the page, which may show later what it hides
    /// now.
    static let forgetJavaScript = """
        (() => {
          const roots = [document];
          for (const root of roots) {
            for (const el of root.querySelectorAll('*')) {
              el.removeAttribute('data-stower-hidden');
              if (el.shadowRoot) roots.push(el.shadowRoot);
            }
          }
          return true;
        })()
        """

    /// Whether a page that was never rendered hides paragraphs of its
    /// article in its markup. Only a rendered page can say what that means.
    static func hidesParagraphs(_ document: Document) throws -> Bool {
        let hidden = "[style~=(?i)display\\s*:\\s*none]"
        let paragraphs = try document.select("main, article, [role=main]").select("p\(hidden), \(hidden) p").array()
        return try paragraphs.count { try $0.text().count >= 80 } >= 3
    }
}
