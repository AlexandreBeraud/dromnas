// Réception des fichiers envoyés depuis la page Minecraft du Hub :
//   POST /mc-import?profil=…&monde=…  un monde en .zip  → <profil>--<monde>.zip
//   POST /mc-icone?profil=…           l'icône du serveur → <profil>--icone.png|jpg
// N'écrit que dans /imports ; le cron vérifie et range (backup/minecraft-demandes.sh).
const http = require('http');
const fs = require('fs');
const path = require('path');

const DOSSIER = '/imports';
const MAX = Number(process.env.MC_IMPORT_MAX_GO || 4) * 1024 ** 3;
const MAX_ICONE = 5 * 1024 ** 2;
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

// type d'après les premiers octets du fichier
const debutDe = octets => Buffer.from(octets);
const ZIP = debutDe([0x50, 0x4b, 0x03, 0x04]);
const PNG = debutDe([0x89, 0x50, 0x4e, 0x47]);
const JPG = debutDe([0xff, 0xd8, 0xff]);

// reçoit le corps de la requête dans /imports, puis choisit le nom final d'après son début
function recevoir(req, res, { taille, max, nommer, dejaLa = false }) {
  if (!taille) return repondre(res, 411, { message: 'Taille du fichier inconnue.' });
  if (taille > max) return repondre(res, 413, { message: `Fichier trop gros : ${max >= 1024 ** 3 ? `${max / 1024 ** 3} Go` : `${max / 1024 ** 2} Mo`} au plus.` });
  if (occupe) return repondre(res, 409, { message: 'Un autre envoi est en cours.' });
  if (dejaLa) return repondre(res, 409, { message: 'Un fichier du même nom attend déjà son import.' });

  occupe = true;
  const part = path.join(DOSSIER, `envoi-${Date.now()}.part`);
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
    const nom = nommer(debut);
    if (!nom.fichier) return terminer(400, { message: nom.erreur });
    fs.renameSync(part, path.join(DOSSIER, nom.fichier));
    terminer(200, { fichier: nom.fichier, taille: recu });
  });
  req.pipe(sortie);
}

const serveur = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://local');
  if (req.method !== 'POST') return repondre(res, 404, { message: 'Introuvable.' });
  const profil = url.searchParams.get('profil') || '';
  const taille = Number(req.headers['content-length'] || 0);

  if (url.pathname === '/mc-import') {
    const monde = url.searchParams.get('monde') || '';
    if (!RE_NOM.test(profil) || !RE_NOM.test(monde)) return repondre(res, 400, { message: 'Profil ou nom de monde invalide.' });
    const fichier = `${profil}--${monde}.zip`;
    return recevoir(req, res, {
      taille, max: MAX,
      dejaLa: fs.existsSync(path.join(DOSSIER, fichier)),
      nommer: d => d.equals(ZIP) ? { fichier } : { erreur: 'Ce fichier n’est pas un zip.' },
    });
  }

  if (url.pathname === '/mc-icone') {
    if (!RE_NOM.test(profil)) return repondre(res, 400, { message: 'Profil invalide.' });
    // une nouvelle icône remplace celle qui attendait encore
    return recevoir(req, res, {
      taille, max: MAX_ICONE,
      nommer: d => {
        const ext = d.equals(PNG) ? 'png' : d.subarray(0, 3).equals(JPG) ? 'jpg' : null;
        if (!ext) return { erreur: 'L’icône doit être une image PNG ou JPG.' };
        for (const e of ['png', 'jpg']) fs.rmSync(path.join(DOSSIER, `${profil}--icone.${e}`), { force: true });
        return { fichier: `${profil}--icone.${ext}` };
      },
    });
  }

  repondre(res, 404, { message: 'Introuvable.' });
});

// Node coupe une requête au bout de 5 min par défaut : un gros monde par Tailscale prend plus longtemps
serveur.requestTimeout = 0;
serveur.listen(3000);
