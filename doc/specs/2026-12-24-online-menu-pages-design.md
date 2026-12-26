# Online menu in pages — design

Agreed with Max on 2026-12-24, after playing the first online game on the
phone. Replaces the single-page layout of `scripts/online_menu.gd`.

## Why

The first version put everything on one page of the small start card:
my games, the friends list with "Retirer" and "Bloquer" on each row, the
add field, the blocked list and the new game toggles. On the phone this was
packed and hard to read. The filter "Chercher un ami" also looked like a
search over all players, but it only filters my friends.

## Pages

The status line ("Ton nom : Max", or the last error) stays at the top of
every page. Only one page shows at a time.

1. **Parties** (what "En ligne" opens):
   - "Nouvelle partie" button, which opens page 2;
   - "Parties en cours", a list that scrolls: invitations first (with
     "Accepter" and "Refuser"), then my games as before (press one to open
     it; "Commencer" on a game I created that waits for answers);
   - "Gérer mes amis" button, which opens page 4;
   - "Retour" goes back to the start menu.
2. **Nouvelle partie**:
   - me ("Max (toi)"), then each invited friend with a "−" button that
     takes them out;
   - a "+" button that opens page 3, hidden once 3 friends are in (4
     players at most);
   - "Annuler" goes back to page 1 and sends nothing;
   - "OK" is greyed out until at least one friend is in. It sends
     `create_game`. If the server accepts, back to page 1, where the game
     shows "En attente de …". If it refuses, stay on the page, keep the
     list, and show the reason in French.
3. **Choisir un ami**:
   - a "Filtre" field and, below it, my friends matching it, in a list
     that scrolls. Friends already invited are not listed;
   - pressing a friend adds them to the new game and goes back to page 2;
   - when the filter is not empty and no friend has exactly that name,
     a button "Ajouter « <filter> »" sends `add_friend` with that exact
     name (the server answers "Aucun joueur de ce nom." if there is
     none). The friend then appears in the list;
   - "Retour" goes back to page 2.
4. **Amis et appareils** ("Gérer mes amis" until 2026-12-26; also my devices):
   - one row per friend ("Léa · en ligne"), with "Retirer" and
     "Bloquer";
   - "Bloqués :" and one row per blocked name with "Débloquer";
   - "Retour" goes back to page 1.

## Checks on the invite list

- Size: done on the phone ("+" hidden at 3, "OK" greyed out at 0), and
  again by the server (`bad_request`).
- Names: the picker only lists friends the server sent, so every name
  exists. The server checks each name again when the game is created
  (`not_friend`: no longer a friend, removed, or has blocked me).
- Every refusal the player can meet gets a French sentence instead of the
  raw code: `not_friend`, `too_many_games`, `too_many_invites`,
  `too_many_adds`, `unknown_game`, as well as the codes already handled.
  After a refusal the lists are fetched again, so a friend who is gone
  disappears.

## Left to the builder

- The pages are sibling containers inside the existing `Online` node of
  `scenes/main.tscn`; one "Retour"/"Annuler" button at the bottom whose
  target depends on the page.
- The server and the protocol do not change.
