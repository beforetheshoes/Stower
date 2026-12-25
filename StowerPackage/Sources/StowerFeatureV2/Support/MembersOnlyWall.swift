/// The block a site shows in place of an article, or after the start of it,
/// to people who are not members.
enum MembersOnlyWall {
    /// Shown with an article that was saved as far as the site shows it.
    static let partialArticleWarning =
        "This article is for members only. Stower saved the part the site shows without signing in."

    /// Looks for the block in the rendered page, and returns "1" if there is
    /// one. The block is marked as hidden, so that it is not taken for a
    /// part of the article.
    ///
    /// Words alone are not enough, as an article may quote them: the block
    /// also has to offer a way to sign in or subscribe. That the site
    /// describes the article as not free is no sign by itself either, since
    /// it does so for its members too. It lets fainter wording count.
    static let findJavaScript = #"""
        (() => {
          if (!document.body) return '';
          const plain = (el) => (el.textContent || '').replace(/\s+/g, ' ').trim();
          const isClosed = new RegExp([
            '\\b(this|the) (post|article|story|content|page|newsletter) is (only |exclusively |available |reserved )*(for|to) ([\\w-]+ ){0,3}(members|subscribers)\\b',
            '\\b(sign up|subscribe|sign in|log in|join|upgrade|become an? [\\w -]{0,30}(member|subscriber)) (now |today )?(for (free )?access to this (post|article|story)|to (continue|keep) reading|to (read|unlock|access|view) (this|the (rest|full|whole)))\\b',
            '\\b(to (continue|keep) reading|to (read|unlock) (this|the (rest|full|whole)) [\\w ]{0,20}),? (please )?(sign in|log in|subscribe|sign up|register|become a)\\b',
          ].join('|'), 'i');
          const offersMembership = /\balready (have an account|a (subscriber|member))\b|\bstart (your |a )?([\w-]+ )?free trial\b/i;
          const signIn = /sign[ -]?(in|up)|log[ -]?in|subscri|register|member|free trial|\bjoin\b/i;
          const isDeclared = [...document.querySelectorAll('script[type="application/ld+json"]')]
            .some((script) => /"isAccessibleForFree"\s*:\s*"?(https?:\/\/schema\.org\/)?false/i.test(script.textContent));
          const isWall = (text) => isClosed.test(text) || (isDeclared && offersMembership.test(text));

          const roots = [document.body];
          for (const root of roots) {
            for (const el of root.querySelectorAll('*')) {
              if (el.shadowRoot) roots.push(el.shadowRoot);
            }
          }
          const isShown = (el) => el.checkVisibility
            ? el.checkVisibility({ visibilityProperty: true, opacityProperty: true })
            : el.getClientRects().length > 0;
          const hasOther = (parent, el) => [...parent.querySelectorAll('p, figure, img, picture, video')]
            .some((other) => !el.contains(other) && !other.contains(el));

          let found = false;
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
                if (plain(parent).length - plain(block).length > 250 || hasOther(parent, block)) break;
                block = parent;
              }
              const offers = [block, ...block.querySelectorAll('a, button')].some((link) =>
                link.matches('a, button') && signIn.test(plain(link) + ' ' + (link.getAttribute('href') || '')));
              if (!offers) continue;
              block.setAttribute('data-stower-hidden', '1');
              found = true;
            }
          }
          return found ? '1' : '';
        })()
        """#
}
