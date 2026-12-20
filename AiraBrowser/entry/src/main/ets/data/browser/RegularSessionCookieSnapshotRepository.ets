import { CookieSnapshotStorage } from './CookieSnapshotStorage';

export class RegularSessionCookieSnapshotRepository extends CookieSnapshotStorage {
  constructor() {
    super('regular');
  }
}
