// Réception d'un monde Minecraft (.zip) envoyé depuis la page Minecraft du Hub.
// N'écrit que dans /imports, sous le nom <profil>--<monde>.zip ; le cron le vérifie,
// le décompresse dans le profil et le supprime (backup/minecraft-demandes.sh).
const http = require('http');
const fs = require('fs');
const path = require('path');

const DOSSIER = '/imports';
const MAX = Number(process.env.MC_IMPORT_MAX_GO || 4) * 1024 ** 3;
const RE_NOM = /^[a-z0-9][a-z0-9-]{0,39}$/;
let occupe = false;

fs.mkdirSync(DOSSIER, { recursive: true });
// envois coupés avant un redémarrage
for (const f of fs.readdirSync(DOSSIER)) {
  if (f.endsWith('.part')) fs.rmSync(path.join(DOSSIER, f), { force: true });
}

function repondre(res, code, corps) {
  if (res.headersSent) return;
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(corps));
}

const serveur = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://local');
  if (req.method !== 'POST' || url.pathname !== '/mc-import') return repondre(res, 404, { message: 'Introuvable.' });

  const profil = url.searchParams.get('profil') || '';
  const monde = url.searchParams.get('monde') || '';
  const taille = Number(req.headers['content-length'] || 0);
  if (!RE_NOM.test(profil) || !RE_NOM.test(monde)) return repondre(res, 400, { message: 'Profil ou nom de monde invalide.' });
  if (!taille) return repondre(res, 411, { message: 'Taille du fichier inconnue.' });
  if (taille > MAX) return repondre(res, 413, { message: `Fichier trop gros : ${MAX / 1024 ** 3} Go au plus.` });
  if (occupe) return repondre(res, 409, { message: 'Un autre envoi est en cours.' });

  const final = path.join(DOSSIER, `${profil}--${monde}.zip`);
  if (fs.existsSync(final)) return repondre(res, 409, { message: 'Un zip du même nom attend déjà son import.' });

  occupe = true;
  const part = `${final}.part`;
  const sortie = fs.createWriteStream(part);
  let recu = 0;
  let debut = Buffer.alloc(0);
  let fini = false;

  const terminer = (code, corps) => {
    if (fini) return;
    fini = true;
    occupe = false;
    if (code !== 200) {
      sortie.destroy();
      fs.rm(part, { force: true }, () => {});
    }
    repondre(res, code, corps);
  };

  req.on('data', morceau => {
    recu += morceau.length;
    if (debut.length < 4) debut = Buffer.concat([debut, morceau]).subarray(0, 4);
    if (recu > taille) {
      terminer(413, { message: 'Fichier plus gros qu’annoncé.' });
      req.destroy();
    }
  });
  req.on('close', () => { if (!req.complete) terminer(400, { message: 'Envoi interrompu.' }); });
  sortie.on('error', () => terminer(500, { message: 'Écriture impossible sur le NAS.' }));
  sortie.on('finish', () => {
    if (fini) return;
    if (recu !== taille) return terminer(400, { message: 'Envoi incomplet.' });
    // un zip commence par « PK\x03\x04 »
    if (!debut.equals(Buffer.from([0x50, 0x4b, 0x03, 0x04]))) return terminer(400, { message: 'Ce fichier n’est pas un zip.' });
    fs.renameSync(part, final);
    terminer(200, { fichier: path.basename(final), taille: recu });
  });
  req.pipe(sortie);
});

// Node coupe une requête au bout de 5 min par défaut : un gros monde par Tailscale prend plus longtemps
serveur.requestTimeout = 0;
serveur.listen(3000);
